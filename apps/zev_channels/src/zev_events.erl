%% Node-local, bounded invalidation fan-out. pg owns topic membership; a shared
%% atomic flag coalesces all topics to at most one pending wakeup per stream.
-module(zev_events).
-moduledoc """
Node-local notifications for processes that read the latest state.

After committing state, `publish/1` wakes topic subscribers without payloads or
history. A subscriber has at most one pending wakeup across all its topics.
Reread current data after a notification. Use a separate reconciliation step
if changes can originate on another node. Delivery uses local members only.
The named OTP pg scope still shares topic terms and subscriber PIDs with
connected Erlang nodes running that scope. Keep credentials out of topics.

`zev_channels` supervises the notifier. Starting `zev_web` also starts
`zev_channels`. Set `max_subscribers` on `zev_channels` before startup to
limit subscribers per node. It defaults to 1024 and honors the existing
`zev_web` setting when no `zev_channels` setting is present.
Channel workers share at most three quarters of this pool by default.
Set `max_channel_subscribers` and `max_subscribers_per_identity` on
`zev_channels` to choose smaller or larger positive limits within the pool.
One stable identity defaults to 32 memberships or half the channel budget,
whichever is smaller. Each budget allows at least one subscription. Invalid settings raise
`{invalid_option, channels, Key, Reason}` without the configuration value.
Use positive integers, with the channel limit no greater than the total
and the identity limit no greater than the channel limit.
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([start_link/0, publish/1, subscribe/1, subscribe_channel/2, replace/2, acknowledge/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).
-doc false.
start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
-doc """
Subscribe the calling process to a list of 1–16 distinct topic terms.
Topics use exact equality. For example, `1` and `1.0` count as two topics.

Returns `{ok, Signal, Hub}`. Subscribe before reading current data. When
`zev_events_changed` arrives, call `acknowledge(Signal)` **before** reading
again. A change during the read can then schedule another notification.
A single notification covers all subscribed topics.

Use this in a connected component's `mount/1` and `handle_info/2`. The
subscription ends when the process or the local notifier `Hub` exits.
The live stream already monitors the notifier. Other subscribers can monitor
`Hub` to detect that they need to subscribe again.

Returns `{error, already_subscribed}` for a second subscription or
`{error, unavailable}` when the topic or subscriber limit is reached.
A five-second timeout returns `{error, unavailable}` and queues cancellation
of this attempt. Retry from the same process. A wakeup already in flight
can still arrive, so treat it as a hint to read the current selection.
Start `zev_channels` first. Calling while the notifier is down can exit.
""".
-spec subscribe([term()]) -> {ok, atomics:atomics_ref(), pid()} |
    {error, unavailable | already_subscribed}.
subscribe(Topics) -> subscribe(Topics, direct).
-doc false.
subscribe_channel(Topics, Identity) ->
    subscribe(Topics, {channel, Identity}).

subscribe(Topics, Class) ->
    Ticket = make_ref(),
    %% The call, cancellation and any retry are ordered from the same
    %% local sender. Only the timed-out attempt can match this ticket.
    try gen_server:call(?MODULE, {subscribe, Ticket, lists:uniq(Topics), Class}, 5000)
    catch exit:{timeout, _} ->
        gen_server:cast(?MODULE, {cancel, self(), Ticket}),
        {error, unavailable}
    end.
-doc """
Change the calling process's subscription to 1–16 distinct topics.

Pass the signal from `subscribe/1`. On `ok`, read the new selection immediately.
Keep using the same signal. A pending or racing notification for an old topic
may still arrive. Acknowledge it as usual and reread the **current** selection.
Replacing topics alone never acknowledges or schedules a notification.

Returns `{error, unavailable}` without changing the subscription if the topic
count is invalid or the signal does not match the caller's current subscription.
Calling while the notifier is down can exit.
""".
-spec replace(atomics:atomics_ref(), [term()]) -> ok | {error, unavailable}.
replace(Signal, Topics) -> gen_server:call(?MODULE, {replace, Signal, lists:uniq(Topics)}).
-doc """
Rearm a subscription after receiving `zev_events_changed`. Returns `ok`.
Use the opaque signal returned by `subscribe/1` in the subscribing process.
""".
-spec acknowledge(atomics:atomics_ref()) -> ok.
acknowledge(Flag) -> zev_metrics:acknowledged(atomics:exchange(Flag, 1, 0)).
-doc """
Wakes local subscribers to `Topic`. Returns `ok`.

Topics are Erlang terms shared with stream declarations. Publish after committing
state; subscribers fetch fresh snapshots. Absent/restarting notifier is a no-op,
leaving reconciliation to heartbeats. Retains no history/payload.
""".
publish(Topic) ->
    %% The saved state remains the authority even while this optional notifier
    %% restarts. Heartbeats reconcile state as well as keeping the socket alive.
    Start = zev_metrics:stamp(),
    {Sent, Combined} = try
        wake(pg:get_local_members(zev_events_pg, Topic), Start, 0, 0)
    catch error:badarg -> {0, 0} end,
    zev_metrics:published(Start, Sent, Combined).

%% No per-recipient clock read or metric update. Preserve the first timestamp
%% while the flag is set, even when another topic changes.
wake([], _, Sent, Combined) -> {Sent, Combined};
wake([Pid | Rest], Start, Sent, Combined) ->
    case ets:lookup(?MODULE, Pid) of
        [{Pid, Flag}] ->
            case atomics:compare_exchange(Flag, 1, 0, Start) of
                ok ->
                    Pid ! zev_events_changed,
                    wake(Rest, Start, Sent + 1, Combined);
                _ -> wake(Rest, Start, Sent, Combined + 1)
            end;
        [] -> wake(Rest, Start, Sent, Combined)
    end.

-doc false.
init([]) ->
    Limit = application:get_env(zev_channels, max_subscribers,
        application:get_env(zev_web, max_subscribers, 1024)),
    validate(max_subscribers, Limit, infinity),
    Channel = application:get_env(zev_channels, max_channel_subscribers, max(1, Limit * 3 div 4)),
    validate(max_channel_subscribers, Channel, {max_subscribers, Limit}),
    PerId = application:get_env(zev_channels, max_subscribers_per_identity, max(1, min(32, Channel div 2))),
    validate(max_subscribers_per_identity, PerId, {max_channel_subscribers, Channel}),
    process_flag(sensitive, true),
    %% A manual restart of this child alone leaves pg running. Remove the
    %% old hub's memberships before any surviving subscriber can rejoin.
    membership(fun(Topic) ->
        pg:leave(zev_events_pg, Topic, pg:get_local_members(zev_events_pg, Topic))
    end, pg:which_local_groups(zev_events_pg)),
    _ = ets:new(?MODULE, [named_table, protected, {read_concurrency, true}]),
    {ok, #{limit => Limit, subscribers => zev_presence:new(), counts => #{},
        channel_count => 0, channel_limit => Channel, per_identity => PerId}}.
validate(Key, N, _) when not is_integer(N); N < 1 ->
    error({invalid_option, channels, Key, expected_positive_integer}, []);
validate(Key, N, {Parent, Max}) when N > Max ->
    error({invalid_option, channels, Key, {exceeds, Parent}}, []);
validate(_, _, _) -> ok.

-doc false.
handle_call({subscribe, Ticket, Topics, Class}, {Pid, _}, #{limit := Limit, subscribers := Subscribers} = State)
        when is_reference(Ticket), is_pid(Pid), node(Pid) =:= node(), length(Topics) > 0,
             length(Topics) =< 16, map_size(Subscribers) < Limit ->
    case {is_map_key(Pid, Subscribers), available(Class, State)} of
        {true, _} -> {reply, {error, already_subscribed}, State};
        {false, false} -> {reply, {error, unavailable}, State};
        {false, true} ->
            Flag = atomics:new(1, []),
            true = ets:insert(?MODULE, {Pid, Flag}),
            membership(fun(T) -> ok = pg:join(zev_events_pg, T, Pid) end, Topics),
            Next = zev_presence:put(Pid, {Flag, Topics, Class, Ticket}, Subscribers),
            {reply, {ok, Flag, self()}, account(Class, 1, State#{subscribers => Next})}
    end;
handle_call({replace, Flag, Topics}, {Pid, _}, #{subscribers := Subscribers} = State)
        when length(Topics) > 0, length(Topics) =< 16 ->
    case zev_presence:find(Pid, Subscribers) of
        {ok, {Flag, Old, Class, Ticket}} ->
            membership(fun(T) -> ok = pg:join(zev_events_pg, T, Pid) end, Topics -- Old),
            %% pg may already have removed a caller that died during the switch.
            membership(fun(T) -> pg:leave(zev_events_pg, T, Pid) end, Old -- Topics),
            Next = zev_presence:put(Pid, {Flag, Topics, Class, Ticket}, Subscribers),
            {reply, ok, State#{subscribers => Next}};
        _ -> {reply, {error, unavailable}, State}
    end;
handle_call(_, _, State) -> {reply, {error, unavailable}, State}.
-doc false.
handle_cast({cancel, Pid, Ticket}, #{subscribers := Subscribers} = State) ->
    case zev_presence:find(Pid, Subscribers) of
        {ok, {_, Topics, Class, Ticket}} ->
            ets:delete(?MODULE, Pid),
            membership(fun(T) -> pg:leave(zev_events_pg, T, Pid) end, Topics),
            Next = zev_presence:remove(Pid, Subscribers),
            {noreply, account(Class, -1, State#{subscribers => Next})};
        _ -> {noreply, State}
    end;
handle_cast(_, State) -> {noreply, State}.
-doc false.
handle_info(Message, #{subscribers := Subscribers} = State) ->
    case zev_presence:down(Message, Subscribers) of
        {Pid, {_, _, Class, _}, Next} ->
            ets:delete(?MODULE, Pid),
            {noreply, account(Class, -1, State#{subscribers => Next})};
        ignore -> {noreply, State}
    end.

%% A call to a pg scope that is gone exits with that call, topic and subscriber
%% included, as the reason, and a crash report adds every queued request. The
%% supervisor restarts both processes after either exit, so stop with a reason
%% that is not reported as a crash and names no subscription.
membership(Change, Topics) ->
    try lists:foreach(Change, Topics)
    catch exit:_ -> exit({shutdown, membership_unavailable})
    end.

available(direct, _) -> true;
available({channel, Id}, #{counts := Counts, channel_count := N, channel_limit := Max, per_identity := PerId}) ->
    N < Max andalso maps:get(Id, Counts, 0) < PerId;
available(_, _) -> false.

account(direct, _, State) -> State;
account({channel, Id}, Delta, #{counts := Counts, channel_count := N} = State) ->
    Next = case maps:get(Id, Counts, 0) + Delta of
        0 -> maps:remove(Id, Counts);
        Total -> Counts#{Id => Total}
    end,
    State#{counts := Next, channel_count := N + Delta}.

%% Topics and identities are often built from account identifiers. Redact
%% every field, as the channel worker does: the state, the last message, the
%% reason and any messages an operator logged with sys:log/2.
-doc false.
format_status(Status) ->
    maps:map(fun(log, _) -> []; (_, _) -> redacted end, Status).
