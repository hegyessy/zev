-module(zev_channels).
-moduledoc """
Authorized requests and current-state broadcasts for one local topic per worker.

Start `zev_channels` with your application. Call `join/4` from the process
that will own the membership. Pass a stable authenticated identity shared across that user's
connections. Each membership with `topics` uses one `zev_events` subscriber
slot, subject to node, channel and identity limits.
The worker checks access, runs your `init/3`, subscribes to the selected
`zev_events` topics, then reads the initial view. Monitor the returned pid.
Leaving, owner exit, a monitored source going down, or loss of the notifier
ends the membership. Discard late messages by pid and join again for fresh
state. A new join always runs authorization again.

After committing, call `zev_events:publish/1` on a selected topic. Every
subscriber, including the writer, can receive its own authorized view as
`{zev_channel, Pid, {view, Ref, Map}}`. Call `seen/2` after applying it.
While waiting, changes collapse into one dirty flag. The next view reflects
current state. This is a broadcast of state, without history or replay.

Commands are serialized within a membership. Their replies bypass view
credit. Check permissions again at the point of mutation in your service.
Revocation of view access sends `{zev_channel, Pid, revoked}` and ends the
membership. The application is responsible for invalidating on access
changes and for keeping its callbacks bounded. Use ordinary Erlang sends
for a known recipient when you don't need these policies.
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([join/4, join_async/4, request/3, request_async/3, seen/2, leave/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).
-export_type([options/0, result/0]).

-doc """
Optional sources for a worker. `topics` selects 1–16 exact event terms.
`window` accepts milliseconds (default zero) or `mailbox` to group signals
already queued at this membership. See `zev_batch:new/1`. An application
with its own bounded notifier can instead provide a `signal` atom sent
directly to the worker. Rearm that source when reading the view.
""".
-type options() :: #{topics => [term()], window => non_neg_integer() | mailbox, signal => atom()}.
-doc "A successful map or an application error such as forbidden or conflict.".
-type result() :: {ok, map()} | {error, atom()}.

-doc "Check join, read and command permissions. An exception ends the membership.".
-callback authorize(Identity :: term(), Topic :: term(), join | view | {request, map()}) -> boolean().
-doc """
Initialize in the membership process after authorization. Monitor any
required application processes here. Any DOWN ends the membership.
""".
-callback init(term(), term(), map()) -> {ok, State :: term(), options()} | {error, atom()}.
-doc "Read the initial snapshot or the next update and retain any application state.".
-callback view(State :: term()) -> {map(), NewState :: term()}.
-doc "Validate and perform a command. Publish changes only after committing.".
-callback handle_request(map(), term()) -> {ok, map(), term()} | {error, atom(), term()}.

-doc "Join and wait up to five seconds for the initial authorized view.".
-spec join(module(), term(), term(), map()) -> {ok, pid(), map()} | {error, atom()}.
join(Mod, Identity, Topic, Params) ->
    case join_async(Mod, Identity, Topic, Params) of
        {ok, Pid} ->
            case await(Pid, joined) of
                {ok, View} -> {ok, Pid, View};
                Error -> Error
            end;
        Error -> Error
    end.

-doc """
Begin a join without waiting for application code. Monitor the worker and
expect `{zev_channel, Pid, {joined, Result}}` or DOWN. As with asynchronous
requests, the owner sets the deadline and admission limit before dispatch.
""".
-spec join_async(module(), term(), term(), map()) -> {ok, pid()} | {error, unavailable}.
join_async(Mod, Identity, Topic, Params) ->
    case gen_server:start(?MODULE, {self(), Mod, Identity, Topic, Params}, []) of
        {ok, Pid} -> {ok, Pid};
        {error, _} -> {error, unavailable}
    end.

-doc """
Wait for one correlated reply. Use a fresh ID. On timeout (five seconds)
a leave is queued behind any running command. Discard late replies.
Rejoin and reconcile before considering another write.
""".
-spec request(pid(), term(), map()) -> result().
request(Pid, Id, Request) ->
    ok = request_async(Pid, Id, Request),
    await(Pid, {request, Id}).

await(Pid, Key) ->
    Ref = monitor(process, Pid),
    try
        receive
            {zev_channel, Pid, {joined, Result}} when Key =:= joined -> Result;
            {zev_channel, Pid, {reply, Id, Result}} when Key =:= {request, Id} -> Result;
            {zev_channel, Pid, revoked} -> {error, forbidden};
            {'DOWN', Ref, process, Pid, _} -> {error, unavailable}
        after 5000 ->
            case Key of joined -> exit(Pid, kill); _ -> leave(Pid) end,
            {error, timeout}
        end
    after demonitor(Ref, [flush]) end.

-doc """
Send from the owning process. Expect `{zev_channel, Pid, {reply, Id, Result}}`
or membership termination. IDs correlate replies and do not deduplicate
writes. Bound outstanding IDs before dispatch and monitor the worker. Prefer
`request/3` for a single caller without pipelining.
""".
-spec request_async(pid(), term(), map()) -> ok.
request_async(Pid, Id, Request) -> gen_server:cast(Pid, {self(), request, Id, Request}).

-doc "Return one view credit. Late or repeated references have no effect.".
-spec seen(pid(), reference()) -> ok.
seen(Pid, Ref) when is_reference(Ref) -> gen_server:cast(Pid, {self(), seen, Ref}).

-doc "End this membership asynchronously. Wait for DOWN if cleanup matters.".
-spec leave(pid()) -> ok.
leave(Pid) -> gen_server:cast(Pid, {self(), leave}).

-doc false.
init({Owner, Mod, Identity, Topic, Params}) ->
    monitor(process, Owner),
    {ok, #{owner => Owner, mod => Mod, identity => Identity, topic => Topic,
           credit => ready, dirty => false}, {continue, Params}}.

-doc false.
handle_continue(Params, S = #{mod := Mod, identity := Identity, topic := Topic}) ->
    try
        case allowed(join, S) of
            false -> reject(forbidden, S);
            true ->
                case Mod:init(Identity, Topic, Params) of
                    {ok, State, Options} -> subscribe(State, Options, S);
                    {error, Reason} -> reject(Reason, S)
                end
        end
    catch _:_ -> reject(unavailable, S) end.

subscribe(State, Opts, S) ->
    Flag = case Opts of
        #{topics := Topics} ->
            monitor(process, zev_events_pg),
            {ok, Signal, Hub} = zev_events:subscribe_channel(Topics, maps:get(identity, S)),
            monitor(process, Hub),
            Signal;
        _ -> none
    end,
    read(joined, S#{state => State, flag => Flag, signal => maps:get(signal, Opts, undefined),
                    batch => zev_batch:new(maps:get(window, Opts, 0))}).

reject(Reason, S) ->
    notify({joined, {error, Reason}}, S),
    {stop, normal, S}.

allowed(Action, #{mod := Mod, identity := Identity, topic := Topic}) ->
    Mod:authorize(Identity, Topic, Action) =:= true.

notify(Event, #{owner := Owner}) -> Owner ! {zev_channel, self(), Event}.

revoked(S) ->
    notify(revoked, S),
    {stop, normal, S}.

-doc false.
handle_cast({Owner, leave}, S = #{owner := Owner}) -> {stop, normal, S};
handle_cast({Owner, seen, Ref}, S = #{owner := Owner, credit := {Ref, Start}}) when is_reference(Ref) ->
    zev_metrics:finish(channel_seen_us, Start),
    deliver(S#{credit := ready});
handle_cast({Owner, request, Id, Request}, S = #{owner := Owner, mod := Mod, state := State}) ->
    try
        {Status, Value, Next} = case allowed({request, Request}, S) of
            true -> Mod:handle_request(Request, State);
            false -> {error, forbidden, State}
        end,
        true = (Status =:= ok andalso is_map(Value)) orelse
               (Status =:= error andalso is_atom(Value)),
        case allowed(view, S) of
            true ->
                notify({reply, Id, {Status, Value}}, S),
                {noreply, S#{state := Next}};
            false -> revoked(S)
        end
    catch _:_ -> {stop, normal, S} end;
handle_cast(_, S) -> {noreply, S}.

-doc false.
handle_call(_, _, S) -> {reply, {error, invalid}, S}.

-doc false.
handle_info({'DOWN', _, process, _, _}, S) -> {stop, normal, S};
handle_info({timeout, _, zev_batch} = Msg, S = #{batch := B}) ->
    batch(zev_batch:handle_info(Msg, B), S);
handle_info(Msg, S = #{flag := Flag, signal := Signal, batch := B})
        when Msg =:= zev_events_changed, Flag =/= none; Msg =:= Signal, Signal =/= undefined ->
    batch(zev_batch:mark(B), S);
handle_info(_, S) -> {noreply, S}.

batch({wait, B}, S) -> {noreply, S#{batch := B}};
batch({flush, B}, S) -> deliver(S#{batch := B, dirty := true}).

deliver(#{dirty := true, credit := ready} = S) ->
    try read(view, S) catch _:_ -> {stop, normal, S} end;
deliver(S) -> {noreply, S}.

read(Kind, S = #{mod := Mod, flag := Flag, state := State}) ->
    case Flag of none -> ok; _ -> zev_events:acknowledge(Flag) end,
    {View, Next} = zev_metrics:time(channel_view_us, fun() -> Mod:view(State) end),
    true = is_map(View),
    case allowed(view, S) of
        false when Kind =:= joined -> reject(forbidden, S);
        false -> revoked(S);
        true when Kind =:= joined ->
            zev_metrics:add(channel_syncs, 1),
            notify({joined, {ok, View}}, S),
            {noreply, S#{state := Next}};
        true ->
            Ref = make_ref(),
            Start = zev_metrics:stamp(),
            notify({view, Ref, View}, S),
            {noreply, S#{state := Next, credit := {Ref, Start}, dirty := false}}
    end.

-doc false.
format_status(Status) -> maps:map(fun(_, _) -> redacted end, Status).
