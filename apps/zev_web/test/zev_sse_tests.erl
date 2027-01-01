-module(zev_sse_tests).
-include_lib("eunit/include/eunit.hrl").

framing_test() ->
    ?assertEqual(<<"id: v1\nevent: card\ndata: one\ndata: two\ndata: three\n\n">>,
        zev_sse:encode(#{id => <<"v1">>, event => <<"card">>, data => <<"one\r\ntwo\rthree">>}, 100)),
    lists:foreach(fun(Event) ->
        ?assertException(error, _, zev_sse:encode(Event, 100))
    end, [#{id => <<"injected\nevent: bad">>, event => <<"card">>, data => <<>>},
        #{id => <<0>>, event => <<"card">>, data => <<>>},
        #{id => <<"1">>, event => <<"card">>, data => <<255>>},
        #{id => <<"1">>, event => <<"card">>, data => binary:copy(<<"a">>, 101)}]).

configurable_large_frames_test() ->
    Limit = 1048576,
    #{stream := #{max_event_bytes := Limit, work_timeout_ms := 12000}} =
        zev_sse:response([large], fun() -> close end,
            #{max_event_bytes => Limit, work_timeout_ms => 12000}),
    Data = binary:copy(~"x", 100000),
    Frame = zev_sse:encode(#{id => ~"1", event => ~"large", data => Data}, Limit),
    ?assert(byte_size(Frame) > 65536),
    ?assertException(error, _, zev_sse:response([large], fun() -> close end,
        #{max_event_bytes => 16777217})),
    ?assertException(error, _, zev_sse:response([large], fun() -> close end,
        #{work_timeout_ms => 0})).

queued_work_completion_survives_delayed_watchdog_test() ->
    Parent = self(),
    {Owner, OwnerRef} = spawn_monitor(fun() ->
        receive {alive, Parent} -> Parent ! {alive, self()} end,
        receive stop -> ok end
    end),
    WorkRef = make_ref(),
    Watch = spawn(fun() ->
        Monitor = monitor(process, Owner),
        receive begin_watch ->
            Now = erlang:monotonic_time(millisecond),
            zev_cowboy_sse:watch(Owner, Monitor, Now + 2000, {WorkRef, Now - 1}, 100)
        end
    end),
    try
        %% Model a completed write whose idle message is already queued when
        %% the watchdog gets CPU time after its active work deadline elapsed.
        Watch ! {idle, WorkRef},
        Watch ! begin_watch,
        wait_watchdog_messages(Watch, 100),
        Owner ! {alive, Parent},
        receive {alive, Owner} -> ok
        after 1000 -> error(completed_work_killed_owner)
        end,
        %% Clearing that old deadline must not disable the next work deadline.
        Watch ! {busy, make_ref()},
        receive {'DOWN', OwnerRef, process, Owner, killed} -> ok
        after 500 -> error(stalled_work_not_bounded)
        end
    after
        Watch ! stop, exit(Owner, kill), demonitor(OwnerRef, [flush])
    end.

wait_watchdog_messages(_, 0) -> error(watchdog_did_not_drain);
wait_watchdog_messages(Watch, Attempts) ->
    case process_info(Watch, message_queue_len) of
        {message_queue_len, 0} -> ok;
        undefined -> error(watchdog_exited);
        _ -> receive after 5 -> wait_watchdog_messages(Watch, Attempts - 1) end
    end.

stream_validation_test() ->
    Response = zev_sse:response([topic], fun() -> close end),
    lists:foreach(fun(R) -> ?assertException(error, _, zev_http:validate(R)) end,
        [Response#{status => 204}, Response#{body => <<"body">>},
         Response#{headers => #{<<"content-type">> => <<"text/html">>}}]),
    ?assertException(error, _, zev_sse:response([], fun() -> close end)),
    ?assertException(error, _, zev_sse:response([topic], fun() -> close end, #{heartbeat_ms => 0})),
    _ = zev_sse:response([topic], fun() -> close end, #{unauthorized => denial()}),
    lists:foreach(fun(Event) ->
        ?assertException(error, _, zev_sse:response([topic], fun() -> close end,
            #{unauthorized => Event, max_event_bytes => 100}))
    end, [#{event => ~"denied", data => <<>>},
        (denial())#{event => ~"denied\ninjected"},
        (denial())#{data => binary:copy(~"x", 100)}, false]).

denial() -> #{id => ~"denied", event => ~"denied", data => ~"clear"}.

transport_test_() ->
    {setup, fun setup/0, fun cleanup/1, fun(State) -> [
        ?_test(metrics(State)), ?_test(live(State)), ?_test(head(State)), ?_test(rejected(State)),
        ?_test(bounded_fanout(State)), ?_test(revoked(State)), ?_test(lifetime(State)),
        ?_test(subscription_race(State)), {timeout, 12, ?_test(slow_reader(State))},
        ?_test(hub_restart(State)), ?_test(membership_restart(State)), ?_test(terminal_before_snapshot(State)),
        ?_test(terminal_after_snapshot(State)), ?_test(terminal_on_heartbeat(State)),
        ?_test(terminal_head(State)), ?_test(streamed_post(State)),
        ?_test(reconnectable_errors(State)), ?_test(initial_failures(State)),
        ?_test(unchanged_snapshot_authorizes_once(State))
    ] end}.
setup() ->
    {ok, _} = application:ensure_all_started(zev_web),
    Table = ets:new(sse_test, [public, set]),
    ets:insert(Table, [{value, <<"initial">>}, {allowed, true}, {snapshots, 0}]),
    Snapshot = fun() ->
        ets:update_counter(Table, snapshots, 1),
        [{value, Value}] = ets:lookup(Table, value),
        #{id => Value, event => <<"card">>, data => Value}
    end,
    Stream = fun(_) -> zev_sse:response([sse_test], Snapshot, #{heartbeat_ms => 50,
        authorize => fun() -> ets:lookup(Table, allowed) =:= [{allowed, true}] end}) end,
    App = zev_web:compile([
        {get, <<"/events">>, Stream},
        {get, <<"/short">>, fun(_) -> zev_sse:response([short], Snapshot,
            #{heartbeat_ms => 50, max_duration_ms => 200}) end},
        {get, <<"/large">>, fun(_) -> zev_sse:response([large], fun() ->
            #{id => integer_to_binary(erlang:unique_integer([positive])), event => <<"card">>,
              data => binary:copy(<<"x">>, 60000)}
        end, #{heartbeat_ms => 1, max_duration_ms => 30000}) end},
        {get, <<"/race">>, fun(_) -> zev_sse:response([race], fun() ->
            case ets:take(Table, race) of
                [] -> ok;
                _ -> ets:insert(Table, {value, <<"saved-during-subscribe">>}), zev_events:publish(race)
            end,
            Snapshot()
        end) end},
        {get, ~"/counted", fun(_) ->
            %% Each snapshot records how many checks this stream had made by then.
            Checks = atomics:new(1, []),
            zev_sse:response([counted], fun() ->
                [{_, Value}] = ets:lookup(Table, counted_value),
                N = ets:update_counter(Table, counted, 1, {counted, 0}),
                ets:insert(Table, {{counted, N}, atomics:get(Checks, 1), Value}),
                #{id => Value, event => ~"card", data => Value}
            end, #{heartbeat_ms => 50, authorize => fun() -> atomics:add(Checks, 1, 1), true end})
        end},
        {get, ~"/denied", fun(_) -> terminal(fun() -> false end,
            fun() -> error(private_snapshot_must_not_run) end) end},
        {get, ~"/denied-after-render", fun(_) ->
            Counter = atomics:new(1, []),
            terminal(fun() -> atomics:add_get(Counter, 1, 1) =:= 1 end,
                fun() -> #{id => ~"private", event => ~"private", data => ~"secret"} end)
        end},
        {post, ~"/terminal", fun(_) -> terminal(fun() ->
            case ets:lookup(Table, allowed) of
                [{allowed, true}] -> true;
                [{allowed, false}] -> false;
                [{allowed, crash}] -> error(authorizer_failed)
            end
        end, fun() ->
            case ets:lookup(Table, snapshot_failure) of
                [{snapshot_failure, true}] -> error(snapshot_failed);
                _ -> Snapshot()
            end
        end) end}
    ], [fun(Ctx, Next) -> zev_http:cookie(<<"finished">>, <<"yes">>, #{http_only => true}, Next(Ctx)) end]),
    {ok, _} = zev_cowboy:start(sse_test, App, #{port => 0}),
    {ranch:get_port(sse_test), Table}.
cleanup({_, Table}) -> zev_cowboy:stop(sse_test), ets:delete(Table).

metrics({Port, _}) ->
    ok = zev_metrics:attach(),
    try
        Initial = ~"retry: 1000\n\nid: initial\nevent: card\ndata: initial\n\n",
        lists:foreach(fun(Header) ->
            Socket = connect(Port, ~"GET", ~"/race", Header),
            try
                until(Socket, Initial),
                [Stream] = pg:get_local_members(zev_events_pg, race),
                case Header of
                    <<>> -> Stream ! stream_expired, closed(Socket, 10);
                    _ -> gen_tcp:close(Socket)
                end
            after gen_tcp:close(Socket) end,
            wait_gone(race, 100)
        end, [<<>>, ~"last-event-id: initial\r\n"]),
        wait_disconnects(2, 100),
        #{sse_syncs := 2, sse_disconnects := 2, sse_write_us := #{count := 2},
          sse_bytes := Bytes} = zev_metrics:snapshot(),
        ?assertEqual(2 * byte_size(Initial), Bytes)
    after zev_metrics:detach() end.

wait_disconnects(_, 0) -> error(missing_disconnect);
wait_disconnects(N, Tries) ->
    case zev_metrics:snapshot() of
        #{sse_disconnects := N} -> ok;
        _ -> timer:sleep(10), wait_disconnects(N, Tries - 1)
    end.

terminal(Authorize, Snapshot) ->
    zev_sse:response([terminal], Snapshot, #{authorize => Authorize,
        unauthorized => denial(), heartbeat_ms => 50}).

terminal_before_snapshot({Port, _}) ->
    Socket = connect(Port, ~"GET", ~"/denied", <<>>),
    try
        Reply = until(Socket, ~"data: clear"),
        contains(Reply, ~"200 OK"), contains(Reply, ~"event: denied"),
        closed(Socket, 10)
    after gen_tcp:close(Socket) end,
    wait_gone(terminal, 100).

terminal_after_snapshot({Port, _}) ->
    Socket = connect(Port, ~"GET", ~"/denied-after-render", <<>>),
    try
        Reply = until(Socket, ~"data: clear"),
        ?assertEqual(nomatch, binary:match(Reply, ~"private")),
        ?assertEqual(nomatch, binary:match(Reply, ~"secret")),
        closed(Socket, 10)
    after gen_tcp:close(Socket) end.

terminal_on_heartbeat({Port, Table}) ->
    Socket = connect(Port, ~"POST", ~"/terminal", <<>>),
    try
        until(Socket, ~"event: card"),
        ets:insert(Table, {allowed, false}),
        contains(until(Socket, ~"data: clear"), ~"event: denied"),
        closed(Socket, 10)
    after ets:insert(Table, {allowed, true}), gen_tcp:close(Socket) end,
    wait_gone(terminal, 100).

terminal_head({Port, _}) ->
    Socket = connect(Port, ~"HEAD", ~"/denied", <<>>),
    try
        Reply = until(Socket, ~"\r\n\r\n"),
        contains(Reply, ~"200 OK"),
        ?assertEqual(nomatch, binary:match(Reply, ~"event: denied")),
        closed(Socket, 10)
    after gen_tcp:close(Socket) end.

streamed_post({Port, _}) ->
    Socket = connect(Port, ~"POST", ~"/terminal", <<>>),
    try contains(until(Socket, ~"event: card"), ~"200 OK")
    after gen_tcp:close(Socket) end.

reconnectable_errors({Port, Table}) ->
    lists:foreach(fun({Key, Value}) ->
        Socket = connect(Port, ~"POST", ~"/terminal", <<>>),
        try
            until(Socket, ~"event: card"),
            ets:insert(Table, {Key, Value}),
            Tail = through_close(Socket, <<>>),
            ?assertEqual(nomatch, binary:match(Tail, ~"event: denied")),
            ?assertEqual(nomatch, binary:match(Tail, ~"data: clear"))
        after
            ets:insert(Table, {allowed, true}),
            ets:delete(Table, snapshot_failure),
            gen_tcp:close(Socket)
        end
    end, [{allowed, crash}, {snapshot_failure, true}]).

initial_failures({Port, Table}) ->
    lists:foreach(fun({Path, Key, Value}) ->
        ets:insert(Table, {Key, Value}),
        Socket = connect(Port, ~"POST", Path, <<>>),
        try
            Reply = through_close(Socket, <<>>),
            contains(Reply, ~"503 Service Unavailable"),
            ?assertEqual(nomatch, binary:match(Reply, ~"event: denied"))
        after
            ets:insert(Table, {allowed, true}),
            ets:delete(Table, snapshot_failure),
            gen_tcp:close(Socket)
        end
    end, [{~"/terminal", allowed, crash}, {~"/terminal", snapshot_failure, true}]),
    %% An unconfigured denial retains the original initial-failure response.
    ets:insert(Table, {allowed, false}),
    Socket = connect(Port, ~"GET", ~"/events", <<>>),
    try contains(through_close(Socket, <<>>), ~"503 Service Unavailable")
    after ets:insert(Table, {allowed, true}), gen_tcp:close(Socket) end.

%% The second check protects a frame about to be sent. A snapshot equal to
%% the frame the client already holds is not sent, so it is checked once.
%% Compare check counts between snapshots, never elapsed time.
unchanged_snapshot_authorizes_once({Port, Table}) ->
    ets:insert(Table, {counted_value, ~"first"}),
    Socket = connect(Port, ~"GET", ~"/counted", <<>>),
    try
        until(Socket, ~"data: first"),
        wait_counted(Table, 3, 400),
        ets:insert(Table, {counted_value, ~"second"}),
        ok = zev_events:publish(counted),
        until(Socket, ~"data: second"),
        wait_counted(Table, ets:lookup_element(Table, counted, 2) + 2, 400)
    after gen_tcp:close(Socket) end,
    wait_gone(counted, 100),
    Snapshots = [{Checks, Value} || [_, Checks, Value] <-
        lists:sort(ets:match(Table, {{counted, '$0'}, '$1', '$2'}))],
    Sent = checks_between(Snapshots, none),
    %% The initial frame and the change were sent; the heartbeats between were not.
    ?assertEqual(2, length([sent || true <- Sent])),
    ?assert(length([unchanged || false <- Sent]) >= 3).

%% One check before each snapshot, and one more after it only if it was sent.
checks_between([{Checks, Value}, {Next, _} = Following | Rest], Previous) ->
    Sent = Value =/= Previous,
    ?assertEqual(case Sent of true -> 2; false -> 1 end, Next - Checks),
    [Sent | checks_between([Following | Rest], Value)];
checks_between(_, _) -> [].

wait_counted(_, _, 0) -> error(missing_snapshots);
wait_counted(Table, N, Tries) ->
    case ets:lookup_element(Table, counted, 2) >= N of
        true -> ok;
        false -> timer:sleep(10), wait_counted(Table, N, Tries - 1)
    end.

through_close(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 2000) of
        {ok, Bytes} -> through_close(Socket, <<Acc/binary, Bytes/binary>>);
        {error, closed} -> Acc;
        Other -> error(Other)
    end.

live({Port, Table}) ->
    Socket = connect(Port, <<"GET">>, <<"/events">>, <<"last-event-id: stale\r\n">>),
    try
        Initial = until(Socket, <<"data: initial">>),
        contains(Initial, <<"200 OK">>), contains(Initial, <<"set-cookie: finished=yes">>),
        contains(Initial, <<"cache-control: no-store">>),
        zev_events:publish(other_topic),
        contains(until(Socket, <<": ping">>), <<": ping">>),
        ets:insert(Table, {value, <<"saved">>}),
        zev_events:publish(sse_test),
        contains(until(Socket, <<"data: saved">>), <<"id: saved">>)
    after gen_tcp:close(Socket) end,
    Reconnected = connect(Port, <<"GET">>, <<"/events">>, <<"last-event-id: initial\r\n">>),
    try contains(until(Reconnected, <<"data: saved">>), <<"id: saved">>)
    after gen_tcp:close(Reconnected) end.
head({Port, Table}) ->
    Before = ets:lookup(Table, snapshots),
    Socket = connect(Port, <<"HEAD">>, <<"/events">>, <<>>),
    try contains(until(Socket, <<"\r\n\r\n">>), <<"200 OK">>)
    after gen_tcp:close(Socket) end,
    ?assertEqual(Before, ets:lookup(Table, snapshots)).
rejected({Port, _}) ->
    Socket = connect(Port, <<"POST">>, <<"/events">>, <<>>),
    try contains(until(Socket, <<"\r\n\r\n">>), <<"405 Method Not Allowed">>)
    after gen_tcp:close(Socket) end.
bounded_fanout(_) ->
    Parent = self(),
    Pid = spawn(fun() ->
        {ok, _, _} = zev_events:subscribe([bounded]),
        Parent ! subscribed,
        receive inspect -> Parent ! {queued, process_info(self(), message_queue_len)} end
    end),
    receive subscribed -> ok after 1000 -> error(subscribe_timeout) end,
    lists:foreach(fun(_) -> zev_events:publish(bounded) end, lists:seq(1, 10000)),
    Pid ! inspect,
    receive {queued, {message_queue_len, N}} -> ?assertEqual(1, N) after 1000 -> error(queue_timeout) end,
    wait_gone(bounded, 100).
revoked({Port, Table}) ->
    Socket = connect(Port, <<"GET">>, <<"/events">>, <<>>),
    try
        until(Socket, <<"event: card">>),
        ets:insert(Table, {allowed, false}),
        %% The route guard is checked on heartbeats, even without publishes.
        closed(Socket, 10)
    after ets:insert(Table, {allowed, true}), gen_tcp:close(Socket) end.
lifetime({Port, _}) ->
    Socket = connect(Port, <<"GET">>, <<"/short">>, <<>>),
    try until(Socket, <<"event: card">>), closed(Socket, 20)
    after gen_tcp:close(Socket) end,
    wait_gone(short, 100).
subscription_race({Port, Table}) ->
    ets:insert(Table, {race, true}),
    Socket = connect(Port, <<"GET">>, <<"/race">>, <<>>),
    try contains(until(Socket, <<"data: saved-during-subscribe">>), <<"id: saved-during-subscribe">>)
    after gen_tcp:close(Socket) end.

slow_reader({Port, _}) ->
    {ok, Socket} = gen_tcp:connect({127,0,0,1}, Port, [binary, {active, false}, {recbuf, 1024}], 1000),
    try
        gen_tcp:send(Socket, <<"GET /large HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n">>),
        %% Read only headers, then stop consuming a rapidly changing snapshot.
        until(Socket, <<"\r\n\r\n">>),
        wait_gone(large, 950)
    after gen_tcp:close(Socket) end.
hub_restart({Port, _}) ->
    Socket = connect(Port, <<"GET">>, <<"/events">>, <<>>),
    try
        until(Socket, <<"event: card">>),
        ok = supervisor:terminate_child(zev_channels_sup, zev_events),
        %% Restart immediately: waiting for the old stream to close used to
        %% conceal the notifier's race against its linked pg process exiting.
        {ok, _} = supervisor:restart_child(zev_channels_sup, zev_events),
        closed(Socket, 10),
        Reconnected = connect(Port, <<"GET">>, <<"/events">>, <<>>),
        try until(Reconnected, <<"event: card">>) after gen_tcp:close(Reconnected) end
    after gen_tcp:close(Socket) end.

membership_restart({Port, Table}) ->
    Socket = connect(Port, ~"GET", ~"/events", <<>>),
    try
        until(Socket, ~"event: card"),
        OldHub = whereis(zev_events),
        Ref = monitor(process, OldHub),
        exit(whereis(zev_events_pg), kill),
        receive {'DOWN', Ref, process, OldHub, _} -> ok
        after 1000 -> error(notifier_not_restarted)
        end,
        closed(Socket, 10),
        %% A supervisor call after the old stream closed observes the completed
        %% sibling restart, without waiting an arbitrary reconnection delay.
        Children = supervisor:which_children(zev_channels_sup),
        {zev_events, NewHub, worker, _} = lists:keyfind(zev_events, 1, Children),
        ?assert(is_pid(NewHub)), ?assertNotEqual(OldHub, NewHub),
        ?assertEqual([], pg:get_local_members(zev_events_pg, sse_test)),
        ets:insert(Table, {value, ~"saved-while-restarting"}),
        Reconnected = connect(Port, ~"GET", ~"/events", <<>>),
        try
            until(Reconnected, ~"data: saved-while-restarting"),
            ets:insert(Table, {value, ~"saved-after-reconnect"}),
            ok = zev_events:publish(sse_test),
            contains(until(Reconnected, ~"data: saved-after-reconnect"), ~"id: saved-after-reconnect")
        after gen_tcp:close(Reconnected) end
    after gen_tcp:close(Socket) end.

connect(Port, Method, Path, Headers) ->
    {ok, Socket} = gen_tcp:connect({127,0,0,1}, Port, [binary, {active, false}], 1000),
    ok = gen_tcp:send(Socket, [Method, <<" ">>, Path, <<" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n">>, Headers, <<"\r\n">>]),
    Socket.
until(Socket, Text) -> until(Socket, Text, <<>>).
until(Socket, Text, Acc) ->
    case binary:match(Acc, Text) of
        nomatch -> {ok, Data} = gen_tcp:recv(Socket, 0, 2000), until(Socket, Text, <<Acc/binary, Data/binary>>);
        _ -> Acc
    end.
closed(_, 0) -> error(stream_not_closed);
closed(Socket, N) ->
    case gen_tcp:recv(Socket, 0, 1000) of
        {error, closed} -> ok;
        {ok, _} -> closed(Socket, N - 1);
        Other -> error(Other)
    end.
wait_gone(_, 0) -> error(subscription_leaked);
wait_gone(Topic, N) ->
    case pg:get_local_members(zev_events_pg, Topic) of
        [] -> ok;
        _ -> timer:sleep(10), wait_gone(Topic, N - 1)
    end.
contains(B, Text) -> ?assertNotEqual(nomatch, binary:match(B, Text)).
