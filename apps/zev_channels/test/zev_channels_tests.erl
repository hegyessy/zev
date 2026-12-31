-module(zev_channels_tests).
-moduledoc false.
-behaviour(zev_channels).
-include_lib("eunit/include/eunit.hrl").
-export([authorize/3, init/3, view/1, handle_request/2]).

authorize({Table, Role}, _, Action) ->
    ets:lookup_element(Table, allowed, 2) andalso
        case Action of {request, _} -> Role =:= editor; _ -> true end.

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
