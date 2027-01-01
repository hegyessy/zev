-module(zev_channels_tests).
-moduledoc false.
-behaviour(zev_channels).
-include_lib("eunit/include/eunit.hrl").
-export([authorize/3, init/3, view/1, handle_request/2]).
-export([log/2]).

%% A channel that fails where its identity says, and values no log event may repeat.
-define(FAULTY, zev_channels_faulty).
-define(IDENTITY, ~"IDENTITY-MARKER").
-define(TOPIC, ~"TOPIC-MARKER").
-define(PARAM, ~"PARAM-MARKER").
-define(REQUEST, ~"REQUEST-MARKER").
-define(OPTION, ~"OPTION-MARKER").
-define(MARKERS, [?IDENTITY, ?TOPIC, ?PARAM, ?REQUEST, ?OPTION, ~"STATE-MARKER", ~"REASON-MARKER"]).

authorize({Table, Role}, _, Action) ->
    ets:lookup_element(Table, allowed, 2) andalso
        case Action of {request, _} -> Role =:= editor; _ -> true end.

init(_, _, #{decline := true}) -> {error, not_a_member};
init(_, _, #{block := Observer}) ->
    Observer ! {waiting, self()},
    receive unblock -> {error, unexpected} end;
init({Table, _}, Topic, Options) ->
    {ok, {Table, Topic}, Options#{topics => [Topic]}}.

view({Table, Topic} = State) ->
    Value = ets:lookup_element(Table, Topic, 2),
    case ets:take(Table, pause) of
        [{pause, Parent}] ->
            Parent ! {reading, self()},
            receive continue -> ok after 1000 -> error(test_timeout) end;
        [] -> ok
    end,
    {#{value => Value}, State}.

handle_request(#{write := N}, {Table, Topic} = State) ->
    commit(Table, Topic, N),
    {ok, #{saved => N}, State};
handle_request(_, State) -> {error, invalid, State}.

commit(Table, Topic, N) ->
    true = ets:insert(Table, {Topic, N}),
    ok = zev_events:publish(Topic).

subscriber_budget_test() ->
    T = setup(),
    Limits = [{max_subscribers, 4}, {max_channel_subscribers, 3}, {max_subscribers_per_identity, 2}],
    Old = [{Key, application:get_env(zev_channels, Key)} || {Key, _} <- Limits],
    try
        ok = supervisor:terminate_child(zev_channels_sup, zev_events),
        ok = application:set_env(zev_channels, max_subscribers, 4),
        ok = application:set_env(zev_channels, max_channel_subscribers, 5),
        ?assertError({invalid_option, channels, max_channel_subscribers, {exceeds, max_subscribers}},
            zev_events:init([])),
        ok = application:set_env(zev_channels, max_channel_subscribers, 3),
        ok = application:set_env(zev_channels, max_subscribers_per_identity, 0),
        ?assertError({invalid_option, channels, max_subscribers_per_identity, expected_positive_integer},
            zev_events:init([])),
        ok = application:set_env(zev_channels, max_subscribers_per_identity, 4),
        ?assertError({invalid_option, channels, max_subscribers_per_identity, {exceeds, max_channel_subscribers}},
            zev_events:init([])),
        [ok = application:set_env(zev_channels, Key, N) || {Key, N} <- Limits],
        {ok, _} = supervisor:restart_child(zev_channels_sup, zev_events),
        A = join(T, editor),
        B = join(T, editor),
        ?assertEqual({error, unavailable}, zev_channels:join(?MODULE, {T, editor}, T, #{})),
        C = join(T, reader),
        ?assertEqual({error, unavailable}, zev_channels:join(?MODULE, {T, other}, T, #{})),
        {ok, _, _} = zev_events:subscribe([live]),
        exit(A, kill),
        down(A),
        wait_for_release(100),
        D = join(T, editor),
        [begin zev_channels:leave(Pid), down(Pid) end || Pid <- [B, C, D]]
    after
        ok = supervisor:terminate_child(zev_channels_sup, zev_events),
        lists:foreach(fun
            ({Key, undefined}) -> application:unset_env(zev_channels, Key);
            ({Key, {ok, Value}}) -> application:set_env(zev_channels, Key, Value)
        end, Old),
        {ok, _} = supervisor:restart_child(zev_channels_sup, zev_events)
    end.

wait_for_release(0) -> error(missing_release);
wait_for_release(N) ->
    case sys:get_state(zev_events) of
        #{channel_count := 2} -> ok;
        _ -> receive after 5 -> wait_for_release(N - 1) end
    end.

setup() ->
    {ok, _} = application:ensure_all_started(zev_channels),
    Table = ets:new(values, [public]),
    true = ets:insert(Table, [{allowed, true}, {Table, 0}]),
    Table.

join(Table, Role) ->
    {ok, Pid, _} = zev_channels:join(?MODULE, {Table, Role}, Table, #{}),
    Pid.

next(Pid, Value) ->
    receive
        {zev_channel, Pid, {view, Ref, View}} ->
            ?assertEqual(#{value => Value}, View),
            Ref
    after 1000 -> error(no_view) end.

down(Pid) ->
    Ref = monitor(process, Pid),
    receive {'DOWN', Ref, process, Pid, _} -> ok after 1000 -> error(leaked_worker) end.

subscribe_before_read_and_rearm_before_reread_test() ->
    T = setup(),
    true = ets:insert(T, {pause, self()}),
    {ok, P} = zev_channels:join_async(?MODULE, {T, reader}, T, #{}),
    receive {reading, P} -> ok after 1000 -> error(no_read) end,
    commit(T, T, 1),
    true = ets:insert(T, {pause, self()}),
    P ! continue,
    receive {zev_channel, P, {joined, {ok, #{value := 0}}}} -> ok after 1000 -> error(no_join) end,
    receive {reading, P} -> ok after 1000 -> error(no_reread) end,
    commit(T, T, 2),
    P ! continue,
    zev_channels:seen(P, next(P, 1)),
    next(P, 2),
    zev_channels:leave(P),
    down(P).

mailbox_window_test() ->
    T = setup(),
    {ok, P, _} = zev_channels:join(?MODULE, {T, editor}, T, #{window => mailbox}),
    ok = sys:suspend(P),
    try
        commit(T, T, 7),
        ok = zev_channels:request_async(P, command, #{write => 1})
    after ok = sys:resume(P) end,
    %% The change signal arrived first, but the queued command runs
    %% and receives its own reply before the grouped view is read.
    receive {zev_channel, P, Msg} ->
        ?assertEqual({reply, command, {ok, #{saved => 1}}}, Msg)
    after 1000 -> error(no_reply) end,
    zev_channels:seen(P, next(P, 1)),
    commit(T, T, 2),
    next(P, 2),
    zev_channels:leave(P),
    down(P).

credit_and_command_replies_are_independent_test() ->
    T = setup(),
    P = join(T, editor),
    R = join(T, reader),
    ?assertEqual({error, forbidden}, zev_channels:request(R, no, #{write => 1})),
    commit(T, T, 1),
    First = next(P, 1),
    next(R, 1),
    [commit(T, T, N) || N <- lists:seq(2, 1000)],
    zev_channels:seen(P, make_ref()),
    [zev_channels:request_async(P, N, #{write => N}) || N <- [1001,1002]],
    lists:foreach(fun(N) ->
        receive {zev_channel, P, Msg} ->
            ?assertEqual({reply, N, {ok, #{saved => N}}}, Msg)
        after 1000 -> error(missing_reply) end
    end, [1001,1002]),
    zev_channels:seen(P, First),
    next(P, 1002),
    zev_channels:seen(P, First),
    commit(T, T, 1003),
    {error, invalid} = zev_channels:request(P, fence, #{}),
    receive {zev_channel, P, _} -> error(duplicate_credit) after 0 -> ok end,
    zev_channels:leave(P),
    zev_channels:leave(R),
    down(P),
    down(R).

revoked_during_read_test() ->
    T = setup(),
    P = join(T, reader),
    true = ets:insert(T, {pause, self()}),
    commit(T, T, 1),
    receive {reading, P} -> ok after 1000 -> error(no_read) end,
    true = ets:insert(T, {allowed, false}),
    P ! continue,
    receive {zev_channel, P, Event} -> ?assertEqual(revoked, Event)
    after 1000 -> error(no_revocation) end,
    down(P),
    ?assertEqual({error, forbidden}, zev_channels:join(?MODULE, {T, reader}, T, #{})).

owner_death_and_notifier_recovery_test() ->
    T = setup(),
    Parent = self(),
    Owner = spawn(fun() ->
        Parent ! {worker, join(T, reader)},
        receive stop -> ok end
    end),
    receive {worker, P} ->
        exit(Owner, kill),
        down(P)
    after 1000 -> error(no_owner) end,
    Old = join(T, reader),
    ok = supervisor:terminate_child(zev_channels_sup, zev_events),
    try
        down(Old),
        commit(T, T, 7),
        ?assertEqual({error, unavailable}, zev_channels:join(?MODULE, {T, reader}, T, #{}))
    after {ok, _} = supervisor:restart_child(zev_channels_sup, zev_events) end,
    {ok, New, #{value := 7}} = zev_channels:join(?MODULE, {T, reader}, T, #{}),
    commit(T, T, 8),
    next(New, 8),
    zev_channels:leave(New),
    down(New).

%% Every place that runs application code, the step that reaches it, and the
%% callback the report must name.
failure_points() ->
    [{{authorize, join}, join, authorize, 3},
     {init, join, init, 3},
     {{view, 1}, join, view, 1},
     {{authorize, view, 1}, join, authorize, 3},
     {{authorize, request}, request, authorize, 3},
     {handle_request, request, handle_request, 2},
     %% The command returned; the view check that follows it raises.
     {{authorize, view, 2}, request, authorize, 3},
     {{view, 2}, refresh, view, 1},
     {{authorize, view, 2}, refresh, authorize, 3}].

raising_callback_is_logged_test() ->
    setup(),
    [begin
        {{Pid, Result}, Events} = logged(fun() ->
            run(Step, identity(#{fail => Point, class => Class}))
        end),
        %% What the owner sees is unchanged: unavailable, and the membership is over.
        ?assertEqual({Point, Step, expected(Step)}, {Point, Step, Result}),
        ?assertNot(is_process_alive(Pid)),
        assert_callback_report(Function, Arity, Class, from(Pid, Events))
    end || {Point, Step, Function, Arity} <- failure_points(), Class <- [error, exit, throw]],
    ok.

wrong_shape_is_logged_test() ->
    setup(),
    [begin
        {{Pid, Result}, Events} = logged(fun() -> run(Step, identity(#{fail => Point})) end),
        ?assertEqual({Point, expected(Step)}, {Point, Result}),
        assert_callback_report(Function, Arity, bad_return, from(Pid, Events))
    end || {Point, Step, Function, Arity} <- [
        {{returns, init}, join, init, 3},
        {{returns, init_error}, join, init, 3},
        {{returns, view, 1}, join, view, 1},
        {{returns, view, 2}, refresh, view, 1},
        {{returns, handle_request}, request, handle_request, 2}]],
    ok.

%% A refusal, an application error and a working membership are not failures.
nothing_is_logged_without_a_failure_test() ->
    setup(),
    {ok, Events} = logged(fun() ->
        {ok, Pid, #{views := 1}} = zev_channels:join(?FAULTY, identity(#{}), ?TOPIC, #{}),
        ?assertEqual({ok, #{}}, zev_channels:request(Pid, 1, #{op => save})),
        ?assertEqual({error, forbidden}, zev_channels:request(Pid, 2, #{op => archive})),
        Pid ! change,
        receive {zev_channel, Pid, {view, Ref, #{views := 2}}} -> zev_channels:seen(Pid, Ref)
        after 5000 -> error(no_view) end,
        zev_channels:leave(Pid),
        down(Pid),
        Gone = identity(#{left => flag(1)}),
        ?assertEqual({error, forbidden}, zev_channels:join(?FAULTY, Gone, ?TOPIC, #{})),
        ok
    end),
    ?assertEqual([], channel_events(Events)).

%% The same answer as a raising callback, but nothing in application code failed.
stopped_notifier_is_not_a_callback_failure_test() ->
    setup(),
    ok = supervisor:terminate_child(zev_channels_sup, zev_events),
    {Result, Events} = try
        logged(fun() ->
            zev_channels:join(?FAULTY, identity(#{options => #{topics => [?TOPIC]}}), ?TOPIC, #{})
        end)
    after {ok, _} = supervisor:restart_child(zev_channels_sup, zev_events) end,
    ?assertEqual({error, unavailable}, Result),
    ?assertEqual([], channel_events(Events)).

%% What an operator reads from a running membership and from the notifier
%% behind it: no identity, topic, parameter or application state.
status_shows_no_membership_test() ->
    setup(),
    Identity = identity(#{options => #{topics => [?TOPIC]}}),
    {ok, Pid, _} = zev_channels:join(?FAULTY, Identity, ?TOPIC, #{param => ?PARAM}),
    try
        ?assertMatch({status, Pid, {module, gen_server}, _}, sys:get_status(Pid)),
        assert_private(sys:get_status(Pid)),
        assert_private(sys:get_status(zev_events))
    after
        zev_channels:leave(Pid),
        down(Pid)
    end.

%% Each mistake in the init/3 options, with the key and reason it is logged under.
invalid_options() ->
    [{#{topic => [board]}, options, {unknown_keys, [topic]}},
     {#{topics => [board], windw => 20, signl => change}, options, {unknown_keys, [signl, windw]}},
     %% A key that is not an atom may come from client parameters: it is not named.
     {#{?OPTION => true}, options, expected_atom_keys},
     {#{{?OPTION} => true, topic => [board]}, options, expected_atom_keys},
     {[{topics, [?OPTION]}], options, expected_map},
     {?OPTION, options, expected_map},
     {#{topics => ?OPTION}, topics, expected_topic_list},
     {#{topics => []}, topics, expected_topic_list},
     {#{topics => [?OPTION | ?OPTION]}, topics, expected_topic_list},
     {#{topics => [{?OPTION, N} || N <- lists:seq(1, 17)]}, topics, expected_topic_list},
     {#{window => ?OPTION}, window, expected_milliseconds_or_mailbox},
     {#{window => 16#100000000}, window, expected_milliseconds_or_mailbox},
     {#{window => -1}, window, expected_milliseconds_or_mailbox},
     {#{window => 1.5}, window, expected_milliseconds_or_mailbox},
     {#{window => leading}, window, expected_milliseconds_or_mailbox},
     {#{signal => ?OPTION}, signal, expected_atom},
     %% The first mistaken key in the order topics, window, signal is reported.
     {#{topics => [board], window => ?OPTION, signal => ?OPTION}, window,
        expected_milliseconds_or_mailbox}].

invalid_options_fail_the_join_test() ->
    setup(),
    [begin
        {{Pid, Result}, Events} = logged(fun() -> run(join, identity(#{options => Options})) end),
        ?assertEqual({Key, Reason, {error, unavailable}}, {Key, Reason, Result}),
        [#{level := error, msg := {report, Report},
           meta := #{report_cb := Format, zev_component := channels}} = Event] = from(Pid, Events),
        ?assertEqual(#{event => zev_channels_invalid_options, callback => {?FAULTY, init, 3},
            error => {invalid_option, channels, Key, Reason}}, Report),
        Line = line(Format, Report),
        assert_contains(Line, ~"zev_channels_faulty:init/3"),
        case Reason of
            {unknown_keys, Keys} -> [assert_contains(Line, atom_to_binary(K)) || K <- Keys];
            _ -> assert_contains(Line, atom_to_binary(Key))
        end,
        assert_private({Event, Line})
    end || {Options, Key, Reason} <- invalid_options()],
    ok.

valid_options_join_test() ->
    setup(),
    {ok, Events} = logged(fun() ->
        [begin
            {ok, Pid, _} = zev_channels:join(?FAULTY, identity(#{options => Options}), ?TOPIC, #{}),
            zev_channels:leave(Pid),
            down(Pid)
        end || Options <- [
            #{},
            #{topics => [{board, 1}]},
            #{topics => [{board, N rem 16} || N <- lists:seq(1, 40)]},
            #{window => 0},
            #{window => 20},
            #{window => 16#ffffffff},
            #{window => mailbox},
            #{signal => change},
            #{topics => [{board, 2}], window => mailbox, signal => change}]],
        ok
    end),
    ?assertEqual([], channel_events(Events)).

%% The issue's first reproduction: a command that raises.
raising_command_test() ->
    setup(),
    {ok, Pid, _} = zev_channels:join(?FAULTY, identity(#{fail => handle_request}), lobby, #{}),
    {Result, Events} = logged(fun() ->
        Reply = zev_channels:request(Pid, 1, #{}),
        down(Pid),
        Reply
    end),
    ?assertEqual({error, unavailable}, Result),
    ?assertNot(is_process_alive(Pid)),
    [#{msg := {report, Report}, meta := #{report_cb := Format}}] = channel_events(Events),
    ?assertMatch(#{callback := {?FAULTY, handle_request, 2}}, Report),
    assert_contains(line(Format, Report), ~"The command may already have committed.").

%% The second: `topic` for `topics` once joined and then never updated.
misspelled_option_test() ->
    setup(),
    Topic = {?FAULTY, board},
    Join = fun(Options) -> zev_channels:join(?FAULTY, identity(#{options => Options}), lobby, #{}) end,
    {Result, Events} = logged(fun() -> Join(#{topic => [Topic]}) end),
    ?assertEqual({error, unavailable}, Result),
    ?assertEqual([], pg:get_local_members(zev_events_pg, Topic)),
    [#{msg := {report, Report}, meta := #{report_cb := Format}}] = channel_events(Events),
    ?assertMatch(#{error := {invalid_option, channels, options, {unknown_keys, [topic]}}}, Report),
    assert_contains(line(Format, Report), ~"unknown keys [topic]"),
    %% The corrected spelling subscribes and receives the update.
    {ok, Pid, _} = Join(#{topics => [Topic]}),
    ?assertEqual([Pid], pg:get_local_members(zev_events_pg, Topic)),
    ok = zev_events:publish(Topic),
    receive {zev_channel, Pid, {view, _, #{views := 2}}} -> ok after 5000 -> error(no_view) end,
    zev_channels:leave(Pid),
    down(Pid).

%% The third: `forbidden` is a command that did not run. A command that ran and
%% removed the caller's own view access answers `revoked`.
command_that_ran_is_not_reported_as_refused_test() ->
    setup(),
    Left = flag(0),
    Identity = identity(#{left => Left}),
    {ok, Events} = logged(fun() ->
        {ok, Pid, _} = zev_channels:join(?FAULTY, Identity, board, #{}),
        ?assertEqual({error, forbidden}, zev_channels:request(Pid, 1, #{op => archive})),
        ?assertEqual(0, atomics:get(Left, 1)),
        ?assert(is_process_alive(Pid)),
        ?assertEqual({error, revoked}, zev_channels:request(Pid, 2, #{op => leave})),
        ?assertEqual(1, atomics:get(Left, 1)),
        down(Pid),
        ok
    end),
    %% Revocation is not a failure of application code.
    ?assertEqual([], channel_events(Events)),
    ?assertEqual({error, forbidden}, zev_channels:join(?FAULTY, Identity, board, #{})).

%% An owner using request_async/3 sees the revocation and no reply for the ID.
revoked_after_an_asynchronous_command_test() ->
    setup(),
    Left = flag(0),
    {ok, Pid, _} = zev_channels:join(?FAULTY, identity(#{left => Left}), board, #{}),
    ok = zev_channels:request_async(Pid, 7, #{op => leave}),
    receive {zev_channel, Pid, Event} -> ?assertEqual(revoked, Event)
    after 5000 -> error(no_revocation) end,
    ?assertEqual(1, atomics:get(Left, 1)),
    down(Pid),
    receive {zev_channel, Pid, Late} -> error({unexpected, Late}) after 0 -> ok end.

identity(Map) -> Map#{name => ?IDENTITY}.

flag(Value) ->
    Left = atomics:new(1, []),
    ok = atomics:put(Left, 1, Value),
    Left.

%% Join and take one step. Return the worker and what its owner saw.
run(Step, Identity) ->
    {ok, Pid} = zev_channels:join_async(?FAULTY, Identity, ?TOPIC, #{param => ?PARAM}),
    Joined = receive {zev_channel, Pid, {joined, Result}} -> Result after 5000 -> error(no_join) end,
    Seen = case {Step, Joined} of
        {join, _} -> Joined;
        {request, {ok, _}} -> zev_channels:request(Pid, 1, #{op => save, body => ?REQUEST});
        {refresh, {ok, _}} ->
            Pid ! change,
            ended
    end,
    down(Pid),
    receive {zev_channel, Pid, Extra} -> error({unexpected, Extra}) after 0 -> ok end,
    {Pid, Seen}.

expected(refresh) -> ended;
expected(_) -> {error, unavailable}.

%% Exactly one event, naming the callback and carrying nothing the callback saw.
assert_callback_report(Function, Arity, Class, Events) ->
    ?assertMatch([_], Events),
    [#{level := error, msg := {report, Report},
       meta := #{report_cb := Format, zev_component := channels}} = Event] = Events,
    ?assertEqual(#{event => zev_channels_callback_failed,
        callback => {?FAULTY, Function, Arity}, class => Class}, Report),
    Line = line(Format, Report),
    assert_contains(Line, iolist_to_binary(io_lib:format("~ts:~ts/~B", [?FAULTY, Function, Arity]))),
    ?assertEqual(Function =:= handle_request,
        binary:match(Line, ~"The command may already have committed.") =/= nomatch),
    assert_private({Event, Line}).

line(Format, Report) ->
    {Text, Args} = Format(Report),
    unicode:characters_to_binary(io_lib:format(Text, Args)).

assert_contains(Line, Part) -> ?assertNotEqual({Line, nomatch}, {Line, binary:match(Line, Part)}).

assert_private(Term) ->
    Text = unicode:characters_to_binary(io_lib:format("~0tp", [Term])),
    ?assertEqual(nomatch, binary:match(Text, ?MARKERS)).

from(Pid, Events) -> [Event || #{meta := #{pid := Logger}} = Event <- Events, Logger =:= Pid].

channel_events(Events) -> [Event || #{meta := #{zev_component := channels}} = Event <- Events].

%% Collect the raw log events of every process while Fun runs. The expected
%% errors stay off the console.
logged(Fun) ->
    Console = case logger:get_handler_config(default) of
        {ok, #{level := Level}} -> Level;
        _ -> none
    end,
    _ = logger:set_handler_config(default, level, none),
    ok = logger:add_handler(?MODULE, ?MODULE, #{level => all, config => self()}),
    try Fun() of
        Result -> {Result, logged()}
    after
        ok = logger:remove_handler(?MODULE),
        _ = logger:set_handler_config(default, level, Console)
    end.

logged() -> receive {log, Event} -> [Event | logged()] after 0 -> [] end.

%% Logger handlers run in the process that logs.
log(Event, #{config := Owner}) ->
    Owner ! {log, Event},
    ok.

non_owner_request_test() ->
    T = setup(),
    Worker = join(T, editor),
    Parent = self(),
    try
        Other = spawn(fun() ->
            Parent ! {self(), zev_channels:request(Worker, 1, #{write => 3})}
        end),
        receive {Other, Result} -> ?assertEqual({error, forbidden}, Result)
        after 1000 -> error(no_refusal) end,
        ?assertEqual(0, ets:lookup_element(T, T, 2)),
        ?assertEqual({ok, #{saved => 4}}, zev_channels:request(Worker, 1, #{write => 4})),
        _ = next(Worker, 4)
    after zev_channels:leave(Worker) end.

private_worker_test() ->
    _ = setup(),
    {ok, Worker, _} = zev_channels:join(?FAULTY, identity(#{}), ?TOPIC, #{}),
    try
        {status, Worker, _, [_, _, _, _, Report]} = sys:get_status(Worker),
        ?assertEqual(nomatch, binary:match(term_to_binary(Report), ?MARKERS)),
        ok = sys:suspend(Worker),
        try
            Worker ! ?IDENTITY,
            ?assertEqual({messages, []}, process_info(Worker, messages)),
            ?assertMatch({message_queue_len, N} when N >= 1, process_info(Worker, message_queue_len))
        after sys:resume(Worker) end
    after zev_channels:leave(Worker) end.

join_failure_test_() -> {timeout, 10, fun() ->
    T = setup(),
    ?assertEqual({error, not_a_member}, zev_channels:join(?MODULE, {T, reader}, T, #{decline => true})),
    ?assertEqual({error, timeout}, zev_channels:join(?MODULE, {T, reader}, T, #{block => self()})),
    receive {waiting, Worker} -> down(Worker)
    after 1000 -> error(missing_join) end
end}.
