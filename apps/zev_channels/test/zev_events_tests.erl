-module(zev_events_tests).
-include_lib("eunit/include/eunit.hrl").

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
            ?assertError({badmatch, false}, zev_events:init([]))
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
