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

A callback that raises an exception, or returns a value of the wrong shape,
ends the membership. A join in progress fails with `{error, unavailable}`.
Each failure logs an error report with `event => zev_channels_callback_failed`,
the `callback` as `{Module, Function, Arity}` and the exception `class`, or
`bad_return` for a wrong shape. The reason, arguments and stack trace are left
out because they can hold credentials or user data, so catch and log the cause
inside your own callback when you need it. A full subscriber table or a stopped
notifier also answers `unavailable`, and writes no such report.
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([join/4, join_async/4, request/3, request_async/3, seen/2, leave/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).
-export([format_report/1]).
-export_type([options/0, result/0]).

-doc """
Optional sources for a worker. `topics` selects 1–16 exact event terms.
`window` accepts 0 to 4294967295 milliseconds (default zero) or `mailbox` to group signals
already queued at this membership. See `zev_batch:new/1`. An application
with its own bounded notifier can instead provide a `signal` atom sent
directly to the worker. Rearm that source when reading the view.

`init/3` may return only these keys. A mistake fails the join with
`{error, unavailable}` and logs an error report with
`event => zev_channels_invalid_options`, the `callback` and
`error => {invalid_option, channels, Key, Reason}` using one of these pairs.
The report never includes a supplied value.

- `options`, `expected_map`
- `options`, `expected_atom_keys`
- `options`, `{unknown_keys, SortedKeys}`
- `topics`, `expected_topic_list`
- `window`, `expected_milliseconds_or_mailbox`
- `signal`, `expected_atom`
""".
-type options() :: #{topics => [term()], window => non_neg_integer() | mailbox, signal => atom()}.
-doc "A successful map or an application error such as forbidden or conflict.".
-type result() :: {ok, map()} | {error, atom()}.

-doc """
Check join, read and command permissions. An exception ends the membership
and is logged without its reason.
""".
-callback authorize(Identity :: term(), Topic :: term(), join | view | {request, map()}) -> boolean().
-doc """
Initialize in the membership process after authorization. Monitor any
required application processes here. Any DOWN ends the membership.
An exception, or an options map with an unknown key or a wrongly shaped
value, fails the join with `unavailable`. The exception is logged without its
reason and the options mistake by key name.
""".
-callback init(term(), term(), map()) -> {ok, State :: term(), options()} | {error, atom()}.
-doc """
Read the initial snapshot or the next update and retain any application state.
An exception ends the membership and is logged without its reason.
""".
-callback view(State :: term()) -> {map(), NewState :: term()}.
-doc """
Validate and perform a command. Publish changes only after committing.
Return `{error, Reason, State}` for a command you refuse without committing.
An exception ends the membership without a reply, even when the command
already committed, and is logged without its reason.
""".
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
Wait for one correlated reply. Use a fresh ID. `{ok, Map}` and your own
`{error, Reason}` are replies from `handle_request/2`. The membership adds
these reasons.

- `{error, forbidden}`: the caller is not the owner or `authorize/3`
  refused the command. `handle_request/2` did not run. The membership continues.
- `{error, revoked}`: view access was revoked and the membership ended before
  a reply. The command may have run and committed, for example when it
  removed the caller's own access.
- `{error, unavailable}`: the membership ended for another reason before a
  reply, such as a callback that raised. The command may have run.
- `{error, timeout}`: no reply within five seconds. The command may still
  run. A leave is queued behind it.

After `revoked`, `unavailable` or `timeout`, discard late replies, then
rejoin and read fresh state before considering another write.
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
            {zev_channel, Pid, revoked} -> {error, revoked};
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

A non-owner request or failed authorization returns `{error, forbidden}`.
In either case the handler
did not run. `{zev_channel, Pid, revoked}` or DOWN without a reply leaves
every outstanding ID uncertain: the command may have run and committed.
Rejoin and read fresh state before deciding.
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
    process_flag(sensitive, true),
    monitor(process, Owner),
    {ok, #{owner => Owner, mod => Mod, identity => Identity, topic => Topic,
           credit => ready, dirty => false}, {continue, Params}}.

-doc false.
handle_continue(Params, S = #{mod := Mod, identity := Identity, topic := Topic}) ->
    try
        case allowed(join, S) of
            false -> reject(forbidden, S);
            true ->
                case callback(Mod, init, [Identity, Topic, Params]) of
                    {ok, State, Options} -> subscribe(State, options(Mod, Options), S);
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
    callback(Mod, authorize, [Identity, Topic, Action]) =:= true.

%% Run application code. The owner only learns that the membership is
%% unavailable or over, so the operator must learn which callback failed.
%% Log fixed fields only: the reason, stack trace and arguments can hold
%% credentials or user data. The throw reaches the caller's catch-all.
callback(Mod, Function, Args) ->
    try apply(Mod, Function, Args) of
        Result ->
            case shaped(Function, Result) of
                true -> Result;
                false -> failed(Mod, Function, length(Args), bad_return)
            end
    catch Class:_ -> failed(Mod, Function, length(Args), Class)
    end.

shaped(authorize, _) -> true;
shaped(init, {ok, _, _}) -> true;
shaped(init, {error, Reason}) -> is_atom(Reason);
shaped(view, {View, _}) -> is_map(View);
shaped(handle_request, {ok, Value, _}) -> is_map(Value);
shaped(handle_request, {error, Reason, _}) -> is_atom(Reason);
shaped(_, _) -> false.

failed(Mod, Function, Arity, Class) ->
    report(#{event => zev_channels_callback_failed,
        callback => {Mod, Function, Arity}, class => Class}).

report(Report) ->
    logger:error(Report, #{zev_component => channels, report_cb => fun ?MODULE:format_report/1}),
    throw(reported).

%% A mistyped key would otherwise join and then never update. Key names are
%% application code. Only atoms are named, so a key copied from client
%% parameters stays out of the log.
options(Mod, Options) ->
    case invalid(Options) of
        none -> Options;
        {Key, Reason} ->
            report(#{event => zev_channels_invalid_options, callback => {Mod, init, 3},
                error => {invalid_option, channels, Key, Reason}})
    end.

invalid(Options) when not is_map(Options) -> {options, expected_map};
invalid(Options) ->
    Keys = maps:keys(Options),
    case {lists:all(fun is_atom/1, Keys), lists:sort(Keys -- [topics, window, signal])} of
        {false, _} -> {options, expected_atom_keys};
        {true, [_ | _] = Unknown} -> {options, {unknown_keys, Unknown}};
        {true, []} ->
            Checks = [{topics, expected_topic_list},
                {window, expected_milliseconds_or_mailbox}, {signal, expected_atom}],
            case [Check || {Key, _} = Check <- Checks, is_map_key(Key, Options),
                    not valid(Key, maps:get(Key, Options))] of
                [] -> none;
                [First | _] -> First
            end
    end.

valid(topics, Topics) ->
    try length(lists:uniq(Topics)) of
        Count -> Count >= 1 andalso Count =< 16
    catch error:_ -> false
    end;
valid(window, Window) -> Window =:= mailbox orelse (is_integer(Window) andalso Window >= 0 andalso Window =< 16#ffffffff);
valid(signal, Signal) -> is_atom(Signal).

-doc false.
format_report(#{event := zev_channels_callback_failed, callback := {Mod, Function, Arity}, class := Class}) ->
    {Failure, Withheld} = case Class of
        bad_return -> {"returned a value of the wrong shape", "value"};
        _ -> {io_lib:format("raised (~ts)", [Class]), "reason"}
    end,
    Outcome = case Function of
        init -> "so the join failed with unavailable.";
        handle_request -> "so the membership ended. The command may already have committed.";
        _ -> "so the membership ended or its join failed with unavailable."
    end,
    {"Channel callback ~ts:~ts/~B ~ts, ~ts "
     "The ~ts is not logged because it can hold credentials or user data.",
        [Mod, Function, Arity, Failure, Outcome, Withheld]};
format_report(#{event := zev_channels_invalid_options, callback := {Mod, Function, Arity},
        error := {invalid_option, channels, Key, Reason}}) ->
    Mistake = case {Key, Reason} of
        {options, expected_map} -> "the options must be a map";
        {options, expected_atom_keys} -> "every key must be an atom";
        {options, {unknown_keys, Keys}} -> io_lib:format("unknown keys ~0tp", [Keys]);
        {topics, _} -> "topics must be a list of 1 to 16 distinct terms";
        {window, _} -> "window must be 0 to 4294967295 milliseconds or mailbox";
        {signal, _} -> "signal must be an atom"
    end,
    {"Channel callback ~ts:~ts/~B returned invalid options, so the join failed with unavailable: ~ts. "
     "The known keys are topics, window and signal. Values are not logged.",
        [Mod, Function, Arity, Mistake]}.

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
            true -> callback(Mod, handle_request, [Request, State]);
            false -> {error, forbidden, State}
        end,
        case allowed(view, S) of
            true ->
                notify({reply, Id, {Status, Value}}, S),
                {noreply, S#{state := Next}};
            false -> revoked(S)
        end
    catch _:_ -> {stop, normal, S} end;
handle_cast({Caller, request, Id, _}, S) when is_pid(Caller) ->
    Caller ! {zev_channel, self(), {reply, Id, {error, forbidden}}},
    {noreply, S};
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
    {View, Next} = zev_metrics:time(channel_view_us, fun() -> callback(Mod, view, [State]) end),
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

%% Status and terminate reports show no field of this process. It is not also
%% marked sensitive: that would stop call tracing of the application's
%% callbacks, which run here.
-doc false.
format_status(Status) -> maps:map(fun(_, _) -> redacted end, Status).
