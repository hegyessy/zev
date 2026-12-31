# Why did the stock count take so long to change?

A clerk watches a box count in an ordinary Erlang application. Use the
same three writes twice. First make the inventory read slow. Then make
the clerk take longer to apply the first update.

From the repository root with Erlang/OTP 28 and rebar3 on your path, run

```sh
examples/metrics/verify
```

Expect a dependency tree with only `zev_channels`, two lines of timings
and two passing tests. The script copies that package's source into a
temporary project and removes it on exit. It starts no web server.

Read the two columns as the longest completed measurements in microseconds.
The deliberate pause is 40 milliseconds, or about 40,000 microseconds.

| Run | Where to look | What it includes |
| --- | --- | --- |
| `slow_read` | `read_us` | Work inside `zev_metrics:read/1`, including the simulated inventory delay |
| `slow_subscriber` | `channel_seen_us` | Time from the channel sending a view until it processes the clerk's `seen/2` acknowledgement |

In [stock_tests.erl](stock_tests.erl), `diagnose/3` attaches after joining
and takes a snapshot after leaving. This isolates one journey in a fresh
VM. On a shared node, the same counters include other traffic. The clerk
sees counts 1 and 3 because the last two writes share a pending wakeup.
The tests check exact counts. Timings depend on scheduling.

The second test leaves the observer idle through 10,001 publications.
Its mailbox stays empty. When the observer crashes, measurement stops
and the same clerk still gets the next update. For a normal shutdown,
call `zev_metrics:detach()` from the process that attached.

## Measure your own application

The observer ships in `zev_channels`. In an Erlang shell connected to a
test node with the package on its code path, run these expressions.
Perform the action in your application between the first two lines.

```erlang
ok = zev_metrics:attach().
Stats = zev_metrics:snapshot().
maps:get(wakeup_us, Stats).
ok = zev_metrics:detach().
disabled = zev_metrics:snapshot().
```

The third line returns a map with `count`, `total` and `max`. For example,
a total of 6,000 microseconds over three samples means the average wait
was 2 ms. A count of zero means no completed wait was measured. A subscriber
that never acknowledges contributes no acknowledgement time.

Only the process that attached can detach. Its exit also ends observation.
Any local process can read the totals. For a long run, poll snapshots
periodically and subtract successive totals and counts. Each maximum covers
the whole observation. A dashboard can read the same numbers without
subscribing to notifications. No event stream builds up between polls.

Keep one test action in flight on an isolated node when attributing work
to it. Confirm the expected state at the client and wait for the server to
process its acknowledgement before taking the last sample. The counters
include every application on that node. They cannot isolate one user in
production. No application can add a topic, session, cookie or other
user-defined label. See `h(zev_metrics, snapshot, 0).` for every field.

## Follow a board update

Run [the two-client check](../../experiments/cluster/README.md#run-a-small-check)
with `cluster_trial metrics.ts`. One edit wakes the board cache, the
channel and the Live component. The component reads and renders the
card, then publishes a second notification that wakes the stream.

| Question | Evidence |
| --- | --- |
| Did the subscriber get behind? | Compare `wakeup_us`, `queue_messages` and `combined`. A signal waiting for credit can stay pending with an empty mailbox. |
| Was the data slow? | Wrap the application read in `zev_metrics:read/1`. The board measures a call to a shared cache, including its queue. |
| Was a component rendering repeatedly? | Compare `render_us` count with `sse_write_us` count. Several renders can lead to a single write. |
| Did the server finish sending? | `sse_write_us` ends when Cowboy returns. `websocket_bytes` counts JSON handed to Cowboy. Neither records browser receipt. |
| Did the client respond? | `channel_seen_us` ends when the channel processes the owner's matching acknowledgement. Live has no equivalent receipt for an SSE frame. |

The lab's `live_ms` measures the time from a request until a headless
client reconstructs the new HTML. To measure DOM work, use a browser
and time the `zev:patched` event. It runs before paint. Use a browser
performance trace to check when the pixels appeared. Server clocks alone
cannot tell you that.
