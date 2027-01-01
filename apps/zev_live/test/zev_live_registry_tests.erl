-module(zev_live_registry_tests).
-include_lib("eunit/include/eunit.hrl").
-export([mount/1, handle_event/3, handle_info/2, render/1, allowed/0, allowed/1]).

unexpected_call_test() ->
    with_limits(#{}, fun() ->
        Registry = whereis(zev_live_registry),
        ?assertEqual({error, unavailable}, gen_server:call(Registry, unexpected)),
        ?assertEqual(Registry, whereis(zev_live_registry)),
        ?assertEqual({error, gone}, zev_live_registry:lookup(~"unknown", ~"binding"))
    end).

limits_validation_test() ->
    Previous = application:get_env(zev_live, limits),
    try
        application:unset_env(zev_live, limits),
        ?assertMatch(#{max_connections := 256, max_anonymous_connections := 224, max_connections_per_session := 16}, zev_live_config:limits()),
        lists:foreach(fun(Value) ->
            application:set_env(zev_live, limits, Value),
            ?assertError({invalid_option, live_limits, _, _}, zev_live_config:limits())
        end, [[], #{unknown => 1}, #{max_anonymous_connections => 0},
            #{max_connections => 4, max_anonymous_connections => 5}, #{max_connections => 0}, #{max_connections => infinity},
            #{max_connections_per_session => -1}, #{request_bytes => 16777217},
            #{render_bytes => 2097153}, #{output_bytes => 2097153}, #{frame_bytes => 1},
            #{callback_timeout_ms => 300001}, #{transport_timeout_ms => 1}]),
        application:set_env(zev_live, limits, #{render_bytes => 2097153}),
        ?assertError({invalid_option, live_limits, render_bytes, {maximum, 2097152}}, zev_live_config:limits()),
        application:set_env(zev_live, limits, #{max_connections => 3, max_connections_per_session => 1}),
        ?assertMatch(#{max_connections := 3, max_connections_per_session := 1, render_bytes := 262144,
            frame_bytes := 1638400},
            zev_live_config:limits())
    after restore_limits(Previous) end.

signed_in_capacity_test() ->
    with_limits(#{max_connections => 8}, fun() ->
        lists:foreach(fun(N) ->
            Id = integer_to_binary(N),
            {ok, _} = attach(Id, Id, Id, self())
        end, lists:seq(1, 7)),
        Full = {error, {capacity, anonymous}},
        ?assertEqual(Full, zev_live_registry:available(~"tab", ~"b", ~"new", #{params => #{user_id => 1}})),
        ?assertEqual(Full, attach(~"new", ~"tab", ~"new", self())),
        ?assertMatch({ok, _}, attach(~"replace", ~"1", ~"1", self())),
        Context = #{state => #{user_id => ~"verified"}},
        ok = zev_live_registry:available(~"tab", ~"b", ~"signed", Context),
        {ok, Signed} = zev_live_registry:attach(~"signed", ~"tab", ~"b", self(),
            (args(~"signed"))#{context => Context}),
        ?assertEqual({error, {capacity, node}},
            zev_live_registry:available(~"second", ~"b", ~"signed", Context)),
        {ok, Pid} = zev_live_registry:lookup(~"replace", ~"1"),
        Ref = monitor(process, Pid), exit(Pid, kill), down(Ref, Pid),
        ?assertMatch({ok, _}, attach(~"new", ~"tab", ~"new", self())),
        Watch = monitor(process, Signed), exit(Signed, kill), down(Watch, Signed),
        ?assertEqual(Full, attach(~"guest", ~"other", ~"guest", self())),
        ok = zev_live_registry:available(~"second", ~"b", ~"signed", Context)
    end).

fair_admission_and_replacement_test() -> with_limits(#{max_connections => 3, max_connections_per_session => 2}, fun() ->
    {ok, A1} = attach(~"a1", ~"tab1", ~"a", self()),
    {ok, A2} = attach(~"a2", ~"tab2", ~"a", self()),
    ?assertEqual({error, {capacity, session}}, attach(~"a3", ~"tab3", ~"a", self())),
    ?assertEqual({error, {capacity, session}}, zev_live_registry:attach(
        ~"a-other-route", ~"tab3", ~"another-route-binding", self(), args(~"a"))),
    {ok, B} = attach(~"b1", ~"tab1", ~"b", self()),
    ?assertEqual({error, {capacity, node}}, attach(~"c1", ~"tab1", ~"c", self())),
    ?assertEqual(ok, zev_live_registry:available(~"tab1", ~"a", ~"a")),
    ?assertEqual({error, {capacity, session}}, zev_live_registry:available(~"tab3", ~"a", ~"a")),
    ?assertEqual({ok, A1}, zev_live_registry:lookup(~"a1", ~"a")),
    Ref = monitor(process, A1),
    {ok, A1New} = attach(~"a1-new", ~"tab1", ~"a", self()),
    down(Ref, A1),
    ?assertNotEqual(A1, A1New),
    ?assertEqual({error, gone}, zev_live_registry:lookup(~"a1", ~"a")),
    ?assertEqual({ok, B}, zev_live_registry:lookup(~"b1", ~"b")),
    ?assertEqual({ok, A2}, zev_live_registry:lookup(~"a2", ~"a")),
    ?assertEqual({error, {capacity, session}}, attach(~"a3", ~"tab3", ~"a", self())),
    Ref2 = monitor(process, A2), exit(A2, kill), down(Ref2, A2),
    ?assertMatch({ok, _}, attach(~"a3", ~"tab3", ~"a", self()))
end).

simultaneous_admission_test() ->
    with_limits(#{max_connections => 8, max_anonymous_connections => 8, max_connections_per_session => 2}, fun() ->
        Owner = self(),
        %% All 32 pass preflight before any attach. Only attach reserves a slot.
        Tabs = [spawn_link(fun() ->
            Id = integer_to_binary(I),
            Session = integer_to_binary(I rem 4),
            ok = zev_live_registry:available(Id, Session, Session),
            Owner ! ready,
            receive go -> Owner ! {result, Session, attach(Id, Id, Session, Owner)} end
        end) || I <- lists:seq(1, 32)],
        [receive ready -> ok after 2000 -> error(preflight_timeout) end || _ <- Tabs],
        [Pid ! go || Pid <- Tabs],
        Results = [receive {result, S, Result} -> {S, Result}
            after 2000 -> error(attach_timeout) end || _ <- Tabs],
        ?assertEqual([~"0", ~"0", ~"1", ~"1", ~"2", ~"2", ~"3", ~"3"],
            lists:sort([S || {S, {ok, _}} <- Results])),
        ?assertEqual(24, length([ok || {_, {error, {capacity, session}}} <- Results])),
        ?assertEqual({error, {capacity, node}}, attach(~"extra", ~"tab", ~"new", Owner))
    end).

death_behind_admission_test() ->
    with_limits(#{max_connections => 1, max_connections_per_session => 1}, fun() ->
        {ok, Old} = attach(~"old", ~"tab", ~"a", self()),
        Ref = monitor(process, Old),
        %% Queue the calls ahead of the document's death notification.
        ok = sys:suspend(zev_live_registry),
        {Check, Start} = try
            Preflight = gen_server:send_request(zev_live_registry, {available, ~"next", ~"a", ~"a", 1}),
            Attach = gen_server:send_request(zev_live_registry,
                {attach, ~"new", ~"next", ~"a", self(), args(~"a")}),
            exit(Old, kill),
            down(Ref, Old),
            {Preflight, Attach}
        after sys:resume(zev_live_registry) end,
        ?assertEqual({reply, ok}, gen_server:receive_response(Check, 2000)),
        {reply, {ok, New}} = gen_server:receive_response(Start, 2000),
        ?assertEqual({ok, New}, zev_live_registry:lookup(~"new", ~"a")),
        ?assertEqual({error, {capacity, session}}, attach(~"extra", ~"tab", ~"a", self()))
    end).

owner_death_and_failed_start_release_capacity_test() ->
    with_limits(#{max_connections => 1, max_connections_per_session => 1}, fun() ->
        ?assertEqual({error, unavailable}, zev_live_registry:attach(
            ~"failed-start", ~"tab", ~"a", self(), maps:remove(components, args(~"a")))),
        Owner = spawn(fun() -> receive stop -> ok end end),
        {ok, Pid} = attach(~"owned", ~"tab", ~"a", Owner),
        Ref = monitor(process, Pid), Owner ! stop, down(Ref, Pid),
        ?assertMatch({ok, _}, attach(~"next", ~"tab", ~"a", self()))
    end).

blocked_mount_does_not_block_the_registry_test() ->
    with_limits(#{max_connections => 2}, fun() ->
        Args = (args(~"a"))#{context => #{block => self()}},
        {ok, Doc} = zev_live_registry:attach(~"a", ~"tab", ~"a", self(), Args),
        receive {mounting, Pid} ->
            ?assertMatch(#{regions := #{~"main" := #{pending := true}}}, zev_live_document:snapshot(Doc)),
            ?assertEqual({ok, Doc}, zev_live_registry:lookup(~"a", ~"a")),
            ?assertMatch({ok, _}, attach(~"b", ~"tab", ~"b", self())),
            Ref = monitor(process, Pid),
            exit(Doc, shutdown),
            down(Ref, Pid)
        after 1000 -> error(no_mount) end
    end).

identifier_collision_does_not_leak_capacity_test() ->
    with_limits(#{max_connections => 2, max_connections_per_session => 2}, fun() ->
        {ok, Original} = attach(~"same-id", ~"tab1", ~"a", self()),
        ?assertEqual({error, unavailable}, attach(~"same-id", ~"tab2", ~"b", self())),
        ?assertEqual({ok, Original}, zev_live_registry:lookup(~"same-id", ~"a")),
        ?assertMatch({ok, _}, attach(~"second-id", ~"tab2", ~"b", self()))
    end).

distributed_lookup_replacement_and_node_loss_test_() -> {timeout, 30, fun() ->
    Paths = [filename:absname(Path) || Path <- code:get_path()],
    Cookie = binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(16))),
    Options = #{connection => standard_io,
        args => ["+S", "2:2", "+SDcpu", "1", "+SDio", "1", "-setcookie", Cookie, "-pa" | Paths]},
    {ok, A, NodeA} = peer:start_link(Options#{name => peer:random_name(zev_live_a)}),
    try
        {ok, B, _NodeB} = peer:start_link(Options#{name => peer:random_name(zev_live_b)}),
        try
            lists:foreach(fun(Peer) ->
                ok = peer:call(Peer, application, set_env,
                    [zev_live, limits, #{max_connections => 2, max_connections_per_session => 1}]),
                {ok, _} = peer:call(Peer, application, ensure_all_started, [zev_live])
            end, [A, B]),
            pong = peer:call(B, net_adm, ping, [NodeA]),
            OwnerA = peer:call(A, erlang, spawn, [timer, sleep, [infinity]]),
            {ok, Old} = peer:call(A, zev_live_registry, attach,
                [~"old-id", ~"same-tab", ~"binding", OwnerA, args(~"session")]),
            ?assertEqual({ok, Old}, peer:call(B, zev_live_registry, lookup, [~"old-id", ~"binding"])),
            ?assertEqual({error, gone}, peer:call(B, zev_live_registry, lookup, [~"old-id", ~"another-session-binding"])),
            #{instance := Instance, ack := 0, html := ~"0"} = ready(A, Old, 100),
            ok = peer:call(B, zev_live_document, event, [Old, ~"main", Instance, 1, ~"increment", #{}]),
            ?assertMatch(#{ack := 1, html := ~"1"}, ready(A, Old, 100)),
            %% A reconnect on B retires A's half-open stream, but another
            %% session using the same document identifier keeps its own stream.
            {ok, Other} = peer:call(A, zev_live_registry, attach,
                [~"other-id", ~"same-tab", ~"other-binding", OwnerA, args(~"other-session")]),
            OwnerB = peer:call(B, erlang, spawn, [timer, sleep, [infinity]]),
            {ok, New} = peer:call(B, zev_live_registry, attach,
                [~"new-id", ~"same-tab", ~"binding", OwnerB, args(~"session")]),
            ?assertEqual(false, peer:call(A, erlang, is_process_alive, [Old])),
            ?assertEqual({ok, New}, peer:call(A, zev_live_registry, lookup, [~"new-id", ~"binding"])),
            ?assertEqual({ok, Other}, peer:call(B, zev_live_registry, lookup, [~"other-id", ~"other-binding"])),
            ?assertEqual({error, {capacity, session}}, peer:call(B, zev_live_registry, attach,
                [~"excess-id", ~"another-tab", ~"binding", OwnerB, args(~"session")])),
            true = peer:call(A, erlang, exit, [OwnerA, kill]),
            await_gone(B, ~"other-id", ~"other-binding", 100),
            {ok, Lost} = peer:call(A, zev_live_registry, attach,
                [~"lost-id", ~"lost-tab", ~"lost-binding", OwnerB, args(~"lost-session")]),
            ?assertEqual({ok, Lost}, peer:call(B, zev_live_registry, lookup, [~"lost-id", ~"lost-binding"])),
            %% An unresponsive peer cannot hold unrelated local events or make
            %% directory lookup wait indefinitely.
            ok = peer:call(A, sys, suspend, [zev_live_registry]),
            UnresponsiveAt = erlang:monotonic_time(millisecond),
            ?assertEqual({error, gone}, peer:call(B, zev_live_registry, lookup, [~"lost-id", ~"lost-binding"])),
            ?assert(erlang:monotonic_time(millisecond) - UnresponsiveAt < 2500),
            ?assertMatch(#{ack := 0, html := ~"0"}, ready(B, New, 100)),
            ok = peer:call(A, sys, resume, [zev_live_registry]),
            ok = peer:stop(A),
            Started = erlang:monotonic_time(millisecond),
            ?assertEqual({error, gone}, peer:call(B, zev_live_registry, lookup, [~"lost-id", ~"lost-binding"])),
            ?assert(erlang:monotonic_time(millisecond) - Started < 2500),
            ?assertMatch(#{ack := 0, html := ~"0"}, ready(B, New, 100))
        after peer:stop(B) end
    after catch peer:stop(A) end
end}.

ready(_, _, 0) -> error(mount_timeout);
ready(Peer, Pid, Attempts) ->
    #{regions := #{~"main" := View}} = peer:call(Peer, zev_live_document, snapshot, [Pid]),
    case View of
        #{pending := true} -> timer:sleep(10), ready(Peer, Pid, Attempts - 1);
        _ -> View
    end.

await_gone(_, _, _, 0) -> error(worker_not_released);
await_gone(Peer, Id, Binding, Attempts) ->
    case peer:call(Peer, zev_live_registry, lookup, [Id, Binding]) of
        {error, gone} -> ok;
        _ -> timer:sleep(10), await_gone(Peer, Id, Binding, Attempts - 1)
    end.
attach(Id, Document, Session, Owner) -> zev_live_registry:attach(Id, Document, Session, Owner, args(Session)).
args(Session) ->
    #{components => #{~"main" => #{module => ?MODULE, authorize => fun ?MODULE:allowed/1}},
        context => #{}, authorize => fun ?MODULE:allowed/0, topic => registry_test, session => Session}.
allowed() -> true.
allowed(_) -> true.
mount(#{block := Observer}) ->
    Observer ! {mounting, self()},
    receive resume -> {ok, 0} end;
mount(_) -> {ok, 0}.
handle_event(~"increment", _, Count) -> {ok, Count + 1}.
handle_info(_, Count) -> {ok, Count}.
render(Count) -> integer_to_binary(Count).
down(Ref, Pid) -> receive {'DOWN', Ref, process, Pid, _} -> ok after 2000 -> error(worker_not_released) end.
with_limits(Limits, Fun) ->
    Previous = application:get_env(zev_live, limits),
    application:stop(zev_live),
    application:set_env(zev_live, limits, Limits),
    {ok, _} = application:ensure_all_started(zev_live),
    try Fun()
    after
        application:stop(zev_live), restore_limits(Previous),
        {ok, _} = application:ensure_all_started(zev_live)
    end.
restore_limits(undefined) -> application:unset_env(zev_live, limits);
restore_limits({ok, Value}) -> application:set_env(zev_live, limits, Value).

registry_recovery_test() ->
    with_limits(#{max_connections => 1}, fun() ->
        lists:foreach(fun(_) ->
            {ok, Doc} = attach(~"id", ~"tab", ~"session", self()),
            Ref = monitor(process, Doc),
            exit(whereis(zev_live_registry), kill),
            down(Ref, Doc),
            %% A supervisor call serializes with the rest_for_one restart.
            Children = supervisor:which_children(zev_live_sup),
            ?assert(is_pid(element(2, lists:keyfind(zev_live_registry, 1, Children)))),
            ?assertEqual({error, gone}, zev_live_registry:lookup(~"id", ~"session"))
        end, [first, second]),
        ?assertMatch({ok, _}, attach(~"id", ~"tab", ~"session", self()))
    end).
