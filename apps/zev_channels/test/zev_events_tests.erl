-module(zev_events_tests).
-include_lib("eunit/include/eunit.hrl").
-export([log/2]).

%% Applications often build topics and identities from account identifiers.
-define(MARKER, ~"SUBSCRIPTION-MARKER").

nonlocal_subscription_test() -> with_fresh_channels(fun() ->
    %% Decode a pid on a different node without starting distribution.
    Node = ~"peer@localhost",
    Remote = binary_to_term(<<131, 88, 119, (byte_size(Node)), Node/binary,
                              1:32, 0:32, 1:32>>),
    State = #{limit => 1, subscribers => #{}},
    ?assertEqual({reply, {error, unavailable}, State},
        zev_events:handle_call({subscribe, make_ref(), [news], direct}, {Remote, make_ref()}, State))
end).

replace_keeps_one_wakeup_across_topics_test() -> with_fresh_channels(fun() ->
    {Pid, Monitor} = subscriber(),
    try
        {ok, Signal, _} = command(Pid, fun() -> zev_events:subscribe([old, shared]) end),
        ok = zev_events:publish(old),
        ok = command(Pid, fun() -> zev_events:replace(Signal, [shared, new, new]) end),
        ?assertEqual([], pg:get_local_members(zev_events_pg, old)),
        ?assertEqual([Pid], pg:get_local_members(zev_events_pg, shared)),
        ?assertEqual([Pid], pg:get_local_members(zev_events_pg, new)),
        ok = zev_events:publish(new),
        ?assertEqual(1, command(Pid, notifications)),
        ok = command(Pid, fun() -> zev_events:acknowledge(Signal) end),
        ok = zev_events:publish(old),
        ?assertEqual(1, command(Pid, notifications)),
        ok = zev_events:publish(new),
        ?assertEqual(2, command(Pid, notifications))
    after stop_subscriber(Pid, Monitor) end
end).

exact_topic_identity_test() -> with_fresh_channels(fun() ->
    ?assertEqual({error, unavailable}, zev_events:subscribe([1.0 | lists:seq(1, 16)])),
    {ok, Signal, _} = zev_events:subscribe([1, 1.0, 1]),
    ?assertEqual([self()], pg:get_local_members(zev_events_pg, 1)),
    ?assertEqual([self()], pg:get_local_members(zev_events_pg, 1.0)),
    ok = zev_events:replace(Signal, [1.0, 2, 2.0]),
    ?assertEqual([], pg:get_local_members(zev_events_pg, 1)),
    lists:foreach(fun(T) ->
        ?assertEqual([self()], pg:get_local_members(zev_events_pg, T))
    end, [1.0, 2, 2.0])
end).

invalid_replacement_preserves_subscription_test() -> with_fresh_channels(fun() ->
    {Pid, Monitor} = subscriber(),
    try
        {ok, Signal, _} = command(Pid, fun() -> zev_events:subscribe([original]) end),
        ?assertEqual({error, unavailable}, zev_events:replace(Signal, [other])),
        lists:foreach(fun(Topics) ->
            ?assertEqual({error, unavailable},
                command(Pid, fun() -> zev_events:replace(Signal, Topics) end))
        end, [[], lists:seq(1, 17)]),
        ok = zev_events:publish(original),
        ?assertEqual(1, command(Pid, notifications))
    after stop_subscriber(Pid, Monitor) end
end).

configured_capacity_is_released_on_disconnect_test() -> configured_capacity(2, {ok, 1}).
legacy_web_capacity_still_applies_test() -> configured_capacity(1, undefined).

configured_capacity(Web, Channels) ->
    {ok, _} = application:ensure_all_started(zev_channels),
    PreviousWeb = application:get_env(zev_web, max_subscribers),
    PreviousChannels = application:get_env(zev_channels, max_subscribers),
    ok = supervisor:terminate_child(zev_channels_sup, zev_events),
    try
        ok = application:set_env(zev_web, max_subscribers, Web),
        ok = set_capacity(zev_channels, Channels),
        {ok, _} = supervisor:restart_child(zev_channels_sup, zev_events),
        ?assertEqual({error, unavailable}, zev_events:subscribe(lists:seq(1, 17))),
        Parent = self(),
        {Subscriber, Ref} = spawn_monitor(fun() ->
            Parent ! {subscribed, self(), zev_events:subscribe([configured_capacity])},
            receive stop -> ok end
        end),
        try
            receive {subscribed, Subscriber, Result} -> ?assertMatch({ok, _, _}, Result)
            after 1000 -> error(subscribe_timeout)
            end,
            ?assertEqual({error, unavailable}, zev_events:subscribe([configured_capacity])),
            Subscriber ! stop,
            receive {'DOWN', Ref, process, Subscriber, normal} -> ok
            after 1000 -> error(disconnect_timeout)
            end,
            {ok, Flag, _} = wait_for_capacity(100),
            ok = zev_events:replace(Flag, [at_capacity]),
            ok = zev_events:publish(at_capacity),
            receive zev_events_changed -> ok after 1000 -> error(notification_timeout) end,
            ok = zev_events:acknowledge(Flag)
        after exit(Subscriber, kill), demonitor(Ref, [flush]) end
    after
        ok = supervisor:terminate_child(zev_channels_sup, zev_events),
        set_capacity(zev_web, PreviousWeb),
        set_capacity(zev_channels, PreviousChannels),
        {ok, _} = supervisor:restart_child(zev_channels_sup, zev_events)
    end.

set_capacity(App, undefined) -> application:unset_env(App, max_subscribers);
set_capacity(App, {ok, Value}) -> application:set_env(App, max_subscribers, Value).

invalid_capacity_rejected_before_startup_test() ->
    Previous = application:get_env(zev_channels, max_subscribers),
    try
        lists:foreach(fun(Value) ->
            ok = application:set_env(zev_channels, max_subscribers, Value),
            ?assertError({invalid_option, channels, max_subscribers, expected_positive_integer},
                zev_events:init([]))
        end, [0, -1, 1.5, ~"1024"])
    after
        set_capacity(zev_channels, Previous)
    end.

immediate_notifier_restarts_keep_supervised_membership_test() -> with_fresh_channels(fun() ->
    Pg = whereis(zev_events_pg),
    %% A live pg is the adverse restart ordering: a notifier must not try to
    %% start that registered scope again while its previous instance still runs.
    true = erlang:suspend_process(Pg),
    try
        lists:foreach(fun(_) ->
            ok = supervisor:terminate_child(zev_channels_sup, zev_events),
            {ok, Hub} = supervisor:restart_child(zev_channels_sup, zev_events),
            ?assert(is_process_alive(Hub)),
            ?assertEqual(Pg, whereis(zev_events_pg))
        end, lists:seq(1, 20))
    after true = erlang:resume_process(Pg) end,
    {Pid, Monitor} = subscriber(),
    try
        ?assertMatch({ok, _, _}, command(Pid, fun() -> zev_events:subscribe([rapid_restart]) end)),
        ok = zev_events:publish(rapid_restart),
        ?assertEqual(1, command(Pid, notifications))
    after stop_subscriber(Pid, Monitor) end
end).

notifier_crash_resets_subscription_state_test() -> crash_resets_subscriptions(zev_events).
membership_crash_resets_subscription_state_test() -> crash_resets_subscriptions(zev_events_pg).

replace_after_manual_notifier_restart_test() -> with_fresh_channels(fun() ->
    {ok, _, _} = zev_events:subscribe([old]),
    ok = supervisor:terminate_child(zev_channels_sup, zev_events),
    {ok, Hub} = supervisor:restart_child(zev_channels_sup, zev_events),
    {ok, Signal, Hub} = zev_events:subscribe([old]),
    ok = zev_events:replace(Signal, [new]),
    ?assertEqual([], pg:get_local_members(zev_events_pg, old)),
    ?assertEqual([self()], pg:get_local_members(zev_events_pg, new))
end).

crash_resets_subscriptions(Child) -> with_fresh_channels(fun() ->
    OldPg = whereis(zev_events_pg),
    OldHub = whereis(zev_events),
    {Pid, Monitor} = subscriber(),
    try
        {ok, OldSignal, OldHub} = command(Pid, fun() -> zev_events:subscribe([old_topic]) end),
        ?assertEqual([Pid], pg:get_local_members(zev_events_pg, old_topic)),
        Victim = whereis(Child),
        handled(zev_channels_sup, fun({'EXIT', P, _}) -> P =:= Victim; (_) -> false end,
            fun() -> exit(Victim, kill) end),
        ?assertNotEqual(OldPg, whereis(zev_events_pg)),
        ?assertNotEqual(OldHub, whereis(zev_events)),
        ?assertNot(is_process_alive(OldPg)),
        ?assertNot(is_process_alive(OldHub)),
        ?assertEqual([], pg:get_local_members(zev_events_pg, old_topic)),
        ?assertEqual([], ets:lookup(zev_events, Pid)),
        {ok, Signal, _} = command(Pid, fun() -> zev_events:subscribe([initial_topic]) end),
        ok = command(Pid, fun() -> zev_events:replace(Signal, [fresh_topic]) end),
        ?assertEqual({error, unavailable},
            command(Pid, fun() -> zev_events:replace(OldSignal, [old_topic]) end)),
        ok = zev_events:publish(old_topic),
        ?assertEqual(0, command(Pid, notifications)),
        ok = zev_events:publish(fresh_topic),
        ?assertEqual(1, command(Pid, notifications)),
        %% Wait for each owner's actual disconnect message, rather than a delay
        %% that could hide leaked membership or unreleased subscriber capacity.
        {ScopeRef, [Pid]} = pg:monitor(zev_events_pg, fresh_topic),
        try
            handled(zev_events, fun({'DOWN', _, process, P, _}) -> P =:= Pid; (_) -> false end,
                fun() -> stop_subscriber(Pid, Monitor) end),
            receive {ScopeRef, leave, fresh_topic, [Pid]} -> ok
            after 1000 -> error(membership_not_released)
            end,
            ?assertEqual([], pg:get_local_members(zev_events_pg, fresh_topic)),
            ?assertEqual([], ets:lookup(zev_events, Pid))
        after pg:demonitor(zev_events_pg, ScopeRef) end
    after exit(Pid, kill), demonitor(Monitor, [flush]) end
end).

%% What an operator reads from a running notifier: no topic, no identity.
status_shows_no_subscription_test() -> with_fresh_channels(fun() ->
    {Pid, Monitor} = subscriber(),
    try
        {ok, _, Hub} = zev_events:subscribe([{account, ?MARKER}]),
        assert_private(sys:get_status(Hub)),
        %% With message logging switched on, the formatted part of the status
        %% still repeats nothing. OTP returns the raw debug options beside it.
        ok = sys:log(Hub, true),
        {ok, _, Hub} = command(Pid, fun() ->
            zev_events:subscribe_channel([{room, ?MARKER}], {user, ?MARKER})
        end),
        {status, Hub, {module, gen_server}, [_, running, _, _, Formatted]} = sys:get_status(Hub),
        assert_private(Formatted)
    after stop_subscriber(Pid, Monitor) end
end).

%% Every field a terminate report prints, including logged messages.
format_status_redacts_every_field_test() ->
    Request = {subscribe, [{room, ?MARKER}], {channel, {user, ?MARKER}}},
    Status = #{state => #{counts => #{{user, ?MARKER} => 1}},
        message => {'$gen_call', {self(), make_ref()}, Request},
        reason => {noproc, {gen_server, call, [zev_events_pg, {join_local, {room, ?MARKER}, self()}]}},
        log => [{in, Request}]},
    Formatted = zev_events:format_status(Status),
    ?assertEqual(lists:sort(maps:keys(Status)), lists:sort(maps:keys(Formatted))),
    assert_private(Formatted).

%% pg is gone and the supervisor has not yet stopped the notifier. pg exits
%% with its own call, topic and subscriber included, and a crash report would
%% add every queued request. Nothing logged may repeat a topic or an identity.
lost_membership_logs_no_subscription_test() -> with_fresh_channels(fun() ->
    Hub = whereis(zev_events),
    Sup = whereis(zev_channels_sup),
    Pg = whereis(zev_events_pg),
    [HubRef, PgRef] = [monitor(process, P) || P <- [Hub, Pg]],
    true = erlang:suspend_process(Sup),
    {Reason, Events} = try
        logged(fun() ->
            true = erlang:suspend_process(Hub),
            exit(Pg, kill),
            receive {'DOWN', PgRef, process, Pg, _} -> ok after 1000 -> error(pg_alive) end,
            %% The first request reaches pg; the others wait in the mailbox.
            Callers = [spawn_monitor(fun() ->
                zev_events:subscribe_channel([{room, ?MARKER, N}], {user, ?MARKER})
            end) || N <- [1, 2, 3]],
            wait_for_queue(Hub, 3, 100),
            true = erlang:resume_process(Hub),
            Exit = receive {'DOWN', HubRef, process, Hub, R} -> R after 1000 -> error(hub_alive) end,
            [receive {'DOWN', Ref, process, Caller, _} -> ok after 1000 -> error(caller_alive) end
                || {Caller, Ref} <- Callers],
            %% Let the supervisor report the exit before the capture ends.
            true = erlang:resume_process(Sup),
            wait_for_restart(Hub, 100),
            Exit
        end)
    after catch erlang:resume_process(Sup) end,
    ?assertNotEqual([], Events),
    assert_private(Events),
    assert_private([logger_formatter:format(Event, #{}) || Event <- Events]),
    ?assertEqual({shutdown, membership_unavailable}, Reason),
    %% The notifier works again after the restart.
    ?assertMatch({ok, _, _}, zev_events:subscribe([{account, ?MARKER}]))
end).

%% A crash report and a crash dump print the mailbox of an ordinary process,
%% and a trace shows each request as it arrives. The length stays readable.
queued_requests_cannot_be_read_test() -> with_fresh_channels(fun() ->
    Hub = whereis(zev_events),
    true = erlang:suspend_process(Hub),
    {Caller, Ref} = spawn_monitor(fun() ->
        zev_events:subscribe_channel([{room, ?MARKER}], {user, ?MARKER})
    end),
    try
        wait_for_queue(Hub, 1, 100),
        ?assertEqual({messages, []}, process_info(Hub, messages)),
        assert_private(process_info(Hub, [messages, dictionary, backtrace]))
    after
        true = erlang:resume_process(Hub),
        receive {'DOWN', Ref, process, Caller, _} -> ok after 1000 -> error(caller_alive) end
    end
end).

wait_for_queue(_, _, 0) -> error(requests_not_queued);
wait_for_queue(Pid, Length, N) ->
    case process_info(Pid, message_queue_len) of
        {message_queue_len, Length} -> ok;
        _ -> receive after 5 -> wait_for_queue(Pid, Length, N - 1) end
    end.

wait_for_restart(_, 0) -> error(notifier_not_restarted);
wait_for_restart(Old, N) ->
    case whereis(zev_events) of
        Pid when is_pid(Pid), Pid =/= Old -> _ = sys:get_state(Pid), ok;
        _ -> receive after 5 -> wait_for_restart(Old, N - 1) end
    end.

assert_private(Term) ->
    Text = unicode:characters_to_binary(io_lib:format("~0tp", [Term])),
    ?assertEqual(nomatch, binary:match(Text, ?MARKER)).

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

with_fresh_channels(Fun) ->
    Running = application:stop(zev_channels) =:= ok,
    {ok, _} = application:ensure_all_started(zev_channels),
    try Fun()
    after
        ok = application:stop(zev_channels),
        %% A running parent application won't start this dependency again.
        case Running of
            true -> {ok, _} = application:ensure_all_started(zev_channels);
            false -> ok
        end
    end.

%% The debug hook observes the incoming message before the callback handles it;
%% the subsequent system call is a barrier after that callback has completed.
handled(Server, Match, Action) ->
    Parent = self(), Tag = make_ref(),
    Debug = fun(State, {in, Message}, _) ->
        case Match(Message) of true -> Parent ! Tag; false -> ok end,
        State;
        (State, _, _) -> State
    end,
    ok = sys:install(Server, {Debug, []}),
    try
        Action(),
        receive Tag -> _ = sys:get_state(Server), ok
        after 1000 -> error(lifecycle_message_not_handled)
        end
    after sys:remove(Server, Debug) end.

subscriber() ->
    spawn_monitor(fun() -> subscriber(0) end).
subscriber(Count) ->
    receive
        zev_events_changed -> subscriber(Count + 1);
        {command, Parent, Ref, notifications} ->
            Parent ! {Ref, Count}, subscriber(Count);
        {command, Parent, Ref, Fun} ->
            Parent ! {Ref, Fun()}, subscriber(Count);
        stop -> ok
    end.
command(Pid, Command) ->
    Ref = make_ref(), Pid ! {command, self(), Ref, Command},
    receive {Ref, Result} -> Result after 1000 -> error(subscriber_command_timeout) end.
stop_subscriber(Pid, Monitor) ->
    Pid ! stop,
    receive {'DOWN', Monitor, process, Pid, normal} -> ok
    after 1000 -> error(subscriber_did_not_stop)
    end.

wait_for_capacity(0) -> error(capacity_not_released);
wait_for_capacity(Attempts) ->
    case zev_events:subscribe([configured_capacity]) of
        {error, unavailable} -> receive after 5 -> wait_for_capacity(Attempts - 1) end;
        Result -> Result
    end.

late_subscription_test_() ->
    {timeout, 15, fun() -> with_fresh_channels(fun() ->
        Hub = whereis(zev_events),
        ok = sys:suspend(Hub),
        try
            ?assertEqual({error, unavailable}, zev_events:subscribe_channel([abandoned], actor))
        after ok = sys:resume(Hub) end,
        {ok, Signal, Hub} = zev_events:subscribe([current]),
        ?assertEqual([], pg:get_local_members(zev_events_pg, abandoned)),
        ?assertEqual([self()], pg:get_local_members(zev_events_pg, current)),
        ?assertMatch(#{channel_count := 0, counts := Counts} when map_size(Counts) =:= 0,
            sys:get_state(Hub)),
        ?assertEqual([{self(), Signal}], ets:lookup(zev_events, self())),
        ok = zev_events:replace(Signal, [replacement]),
        ok = zev_events:publish(replacement),
        receive zev_events_changed -> ok after 1000 -> error(missing_wakeup) end,
        ok = zev_events:acknowledge(Signal)
    end) end}.

stale_cancellation_test() -> with_fresh_channels(fun() ->
    Old = make_ref(),
    Hub = whereis(zev_events),
    {ok, _, Hub} = gen_server:call(Hub, {subscribe, Old, [old], direct}),
    gen_server:cast(Hub, {cancel, self(), Old}),
    {ok, Current, Hub} = zev_events:subscribe_channel([current], actor),
    gen_server:cast(Hub, {cancel, self(), Old}),
    ?assertEqual({error, already_subscribed}, zev_events:subscribe([again])),
    ?assertEqual(ok, zev_events:replace(Current, [fresh])),
    ?assertMatch(#{channel_count := 1, counts := #{actor := 1}}, sys:get_state(Hub)),
    ?assertEqual([self()], pg:get_local_members(zev_events_pg, fresh))
end).

diagnostic_status_test() -> with_fresh_channels(fun() ->
    Hub = whereis(zev_events),
    ok = sys:log(Hub, true),
    try
        Topic = ~"private-topic-for-status-test",
        {ok, _, Hub} = zev_events:subscribe([Topic]),
        %% sys includes raw, operator-enabled debug data outside the
        %% gen_server report. Only the latter goes through format_status.
        {status, Hub, _, [_, _, _, Debug, Report]} = sys:get_status(Hub),
        ?assertNotEqual(nomatch, binary:match(term_to_binary(Debug), Topic)),
        ?assertEqual(nomatch, binary:match(term_to_binary(Report), Topic))
    after sys:log(Hub, false) end
end).

repeated_failures_recover_test() -> with_fresh_channels(fun() ->
    Supervisor = whereis(zev_channels_sup),
    lists:foreach(fun(Child) ->
        Victim = whereis(Child),
        handled(zev_channels_sup, fun({'EXIT', P, _}) -> P =:= Victim; (_) -> false end,
            fun() -> exit(Victim, kill) end),
        ?assertEqual(Supervisor, whereis(zev_channels_sup)),
        ?assert(is_pid(whereis(Child))),
        ?assertNotEqual(Victim, whereis(Child))
    end, [zev_events, zev_events_pg]),
    ?assertMatch({ok, _, _}, zev_events:subscribe([after_restarts]))
end).
