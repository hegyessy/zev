-module(zev_metrics).
-moduledoc """
Measure local notifications, channel delivery and Live rendering on demand.

Call from a long-lived process, for example an Erlang shell in a test VM.

```erlang
ok = zev_metrics:attach(),
ok = zev_events:publish(board),
#{publications := 1} = zev_metrics:snapshot(),
ok = zev_metrics:detach().
```

One observer owns a fixed set of counters for the node. Readers pull totals.
No callbacks or messages go to the observer. A blocked reader misses
intermediate samples and cannot delay delivery. If the owner exits, Erlang
removes the counters. A shell exception can restart the evaluator and end
the observation. Use a dedicated process for longer runs. No application startup or dashboard is required.

Use a dedicated VM and take snapshots either side of a single action after
clients settle. Subtract counts and totals, or start a fresh observation
for a new maximum. Concurrent activity on the VM contributes to the same
numbers. No names, topics, payloads, process IDs or credentials are collected.

Applications use `attach/0`, `snapshot/0`, `read/1` and `detach/0`.
Other exports are internal instrumentation shared by matching Zev packages.
Only built-in metric keys are recorded.
""".
-compile(warn_missing_doc).
-export([attach/0, detach/0, snapshot/0, read/1]).
-export([add/2, published/3, time/2, stamp/0, finish/2, acknowledged/1]).

-define(COUNTS, [publications, wakeups, combined, channel_syncs, sse_syncs, sse_bytes,
                 sse_disconnects, websocket_bytes, websocket_disconnects]).
-define(SAMPLES, [publish_us, wakeup_us, queue_messages, read_us, channel_view_us,
                  channel_seen_us, render_us, sse_write_us]).

-doc "Start a fresh observation owned by the calling process. A second attach leaves it intact.".
-spec attach() -> ok | {error, already_attached}.
attach() ->
    try ets:new(?MODULE, [named_table, protected, {read_concurrency, true}]) of
        Table ->
            Since = clock(),
            Rows = [{Name, Since, atomics:new(Width, [])}
                    || {Width, Names} <- [{1, ?COUNTS}, {3, ?SAMPLES}], Name <- Names],
            true = ets:insert(Table, Rows),
            ok
    catch error:badarg -> {error, already_attached} end.

-doc "Stop collecting and discard the totals. Only the attaching process can do this.".
-spec detach() -> ok | {error, not_owner}.
detach() ->
    case ets:info(?MODULE, owner) of
        undefined -> ok;
        P when P =:= self() -> ets:delete(?MODULE), ok;
        _ -> {error, not_owner}
    end.

-doc """
Read cumulative counters and samples, or `disabled` when nobody is observing.

* `publications` counts local publish calls. `wakeups` counts notifications
  sent and `combined` counts subscriber notifications already pending.
* `publish_us` measures local fan-out. `wakeup_us` runs from the start of
  the first pending publication until the subscriber rearms its signal.
  This includes scheduling, batching and waiting for credit. `queue_messages`
  samples remaining messages in that subscriber's mailbox at rearm.
* `read_us` covers explicit `read/1` calls. `channel_view_us` covers the
  view callback. `render_us` covers Live render callbacks including previews.
* `channel_syncs` counts successful channel joins, including rejoins.
  A server cannot tell a new client from a returning one.
* `channel_seen_us` runs from sending a channel update until its worker
  processes the matching owner acknowledgement. Initial joins have no credit.
* `sse_syncs` counts first data writes on streams including reconnects.
  `sse_write_us` times successful Cowboy body calls. `sse_bytes` includes
  retry, heartbeat and terminal data. `websocket_bytes` counts encoded
  JSON handed to Cowboy. Both omit transport framing. Neither proves display.
* `sse_disconnects` counts established streams ending through the watchdog,
  including rotation and abrupt loss. `websocket_disconnects` counts socket
  termination callbacks, which a hard kill can bypass.

Samples contain `count`, `total` and `max` in microseconds or messages.
Every completed operation is eligible. Failed callbacks and unfinished
waits have no duration. A sample can overlap another, for example a read
inside a view. Fields are independent atomic reads, so a concurrent update
can be partially visible. For exact counts wait for work to finish.
""".
-spec snapshot() -> disabled | map().
snapshot() ->
    try ets:tab2list(?MODULE) of
        [] -> disabled;
        Rows -> #{Name => value(Name, Ref) || {Name, _, Ref} <- Rows}
    catch error:badarg -> disabled end.

value(Name, Ref) ->
    case lists:member(Name, ?COUNTS) of
        true -> atomics:get(Ref, 1);
        false -> #{count => atomics:get(Ref, 1), total => atomics:get(Ref, 2),
                   max => atomics:get(Ref, 3)}
    end.

-doc """
Time a successful data read. Runs the function once in the caller with
its normal result and exception behavior. For example, replace
`board_store:read()` with `zev_metrics:read(fun board_store:read/0)`.
""".
-spec read(fun(() -> T)) -> T.
read(Fun) -> time(read_us, Fun).

%% The opaque notifier flag reserves 0 for idle and 1 for an untimed wakeup.
clock() -> erlang:monotonic_time() - erlang:system_info(start_time) + 2.

-doc false.
-spec stamp() -> pos_integer().
stamp() ->
    case ets:whereis(?MODULE) of
        undefined -> 1;
        _ -> clock()
    end.

-doc false.
-spec time(atom(), fun(() -> T)) -> T.
time(Key, Fun) ->
    Start = stamp(),
    Value = Fun(),
    finish(Key, Start),
    Value.

-doc false.
-spec finish(atom(), pos_integer()) -> ok.
finish(_, 1) -> ok;
finish(Key, Start) ->
    sample(Key, Start, erlang:convert_time_unit(clock() - Start, native, microsecond)).

-doc false.
-spec acknowledged(non_neg_integer()) -> ok.
acknowledged(Start) when Start > 1 ->
    finish(wakeup_us, Start),
    {message_queue_len, Length} = process_info(self(), message_queue_len),
    sample(queue_messages, Start, Length);
acknowledged(_) -> ok.

-doc false.
-spec add(atom(), non_neg_integer()) -> ok.
add(Key, N) ->
    case ets:whereis(?MODULE) of
        undefined -> ok;
        _ -> count(Key, N, clock())
    end.

-doc false.
-spec published(pos_integer(), non_neg_integer(), non_neg_integer()) -> ok.
published(1, _, _) -> ok;
published(Start, Sent, Combined) ->
    finish(publish_us, Start),
    count(publications, 1, Start),
    count(wakeups, Sent, Start),
    count(combined, Combined, Start).

count(Key, N, Start) ->
    case lookup(Key) of
        {Since, Ref} when Since =< Start -> atomics:add(Ref, 1, N);
        _ -> ok
    end.

sample(Key, Start, N) ->
    case lookup(Key) of
        {Since, Ref} when Since =< Start ->
            atomics:add(Ref, 1, 1),
            atomics:add(Ref, 2, N),
            maximum(Ref, atomics:get(Ref, 3), N);
        _ -> ok
    end.

%% The owner may detach or die at any point during a measurement.
lookup(Key) ->
    try ets:lookup(?MODULE, Key) of
        [{_, Since, Ref}] -> {Since, Ref};
        [] -> none
    catch error:badarg -> none end.

maximum(Ref, Old, N) when N > Old ->
    case atomics:compare_exchange(Ref, 3, Old, N) of
        ok -> ok;
        New -> maximum(Ref, New, N)
    end;
maximum(_, _, _) -> ok.
