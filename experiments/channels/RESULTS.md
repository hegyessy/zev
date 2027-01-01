# Choosing a delivery path

Use HTTP for reads and occasional commands. Add a channel when an independent
client needs fresh state or frequent commands. Keep Live on POST and SSE
for rendered pages. Both can call the same domain service. Changing the
transport cannot settle an uncertain write.

Run [the acceptance checks](README.md#run-the-acceptance-checks) first.
The bridge follows a Live move, a socket move and a commit with no reply
through versions 7, 8 and 9. An Erlang subscriber reads all three.
A denied join returns no board. A newly authorized socket reads version 9
and a stale edit fails without another commit. The separate headless game
checks crossing, movement authority and disconnect cleanup. A named board
slot can recover without resetting a sibling game.

## What can be combined?

| Operation and authority | Order and acknowledgement | Overload and recovery |
| --- | --- | --- |
| [Card move](room_probe.erl) in the SQLite board | The store checks the card revision and orders commits by board version. Each command gets its own result while connected. An authorized sender can see its own snapshot before the reply. | One outstanding view per membership. Combine invalidations while waiting for `seen`. Rejoin for current state after a lost reply. A newer snapshot alone cannot prove which writer won. Use a [durable receipt](../../examples/board/README.md) when that distinction matters. |
| [Cursor burst](../concurrency/station_room.erl) in a room | The room keeps the most recent position per process. Acceptance updates that position. There is no promise that peers saw each intermediate point. | The client samples at most once per 100 ms. The room groups notifications in 16 ms windows after a leading update. Monitor cleanup removes departed cursors. Report current position again on reconnect. |
| [Editor submission](../concurrency/editor.js) to an in-memory document | The room orders edits within an epoch. HTTP 200 confirms an applied edit. A 409 supplies the conflicting state for a merge. Never combine command replies, even when preview renders collapse. | One edit in flight per editor. Further typing stays local. Oversize drafts pause. If a reply disappears, preserve the visible draft, pause and compare with a fresh copy before editing again. Restart can change the epoch and discard the document. |

The [editor browser check](../concurrency/browser_test.ts) waits for a
successful POST at the proxy, discards the response and checks both the
peer's preview and the sender's warning and draft. See the [cursor and
editor instructions](../concurrency/README.md#check-it). For a history
such as chat, store every entry with a commit-ordered cursor. Subscribe
before reading the backlog, page from the last applied cursor and repeat
after wakeup or reconnect. A sequence allocated before commit can skip a
late commit. A coalesced signal alone cannot deliver history.

## Smallest installation

Keep the existing split. On OTP 28, start `zev_channels` with the host
application. It has no third-party dependencies. The notifier uses local
`pg` membership and one pending flag per subscriber. A monitor detects a
dead owner or source. It cannot protect a live, stalled reader from an
unbounded stream of sends. Live can keep using this notifier directly.

For example, a caller that already owns authorization and needs only a
fresh counter can continue to rearm then read.

```erlang
{ok, Flag, Hub} = zev_events:subscribe([~"visits"]),
Ref = monitor(process, Hub),
{Initial, _} = counter:view(~"visits"),
receive
    zev_events_changed ->
        ok = zev_events:acknowledge(Flag),
        counter:view(~"visits");
    {'DOWN', Ref, process, Hub, _} -> resubscribe
end.
```

When the same caller needs an authorized command and a view, put the
callbacks in the application. Here is the happy path from the
[isolated consumer](../../examples/channels/zev_channels_consumer_tests.erl).

```erlang
{ok, Pid, Initial} = zev_channels:join(counter, editor, ~"visits", #{}),
Monitor = monitor(process, Pid),
{ok, Result} = zev_channels:request(Pid, 1, #{~"op" => ~"increment"}),
receive
    {zev_channel, Pid, {view, Credit, #{~"count" := 1}}} ->
        ok = zev_channels:seen(Pid, Credit)
end,
ok = zev_channels:leave(Pid),
receive {'DOWN', Monitor, process, Pid, normal} -> ok end.
```

Use a stable authenticated identity in a real host. The worker subscribes
before reading, serializes requests per membership and checks permission
again. Recheck access in the mutation itself. Monitor the worker, discard
stale messages by PID and rejoin after failure. For remote clients add
`zev_websocket` with Cowboy. Only that adapter needs to handle framing,
request IDs and slots. Run `examples/channels/verify` for both dependency
trees and complete examples.

[Phoenix Channels](https://hexdocs.pm/phoenix/channels.html) also puts
topic authorization and inbound commands in channel callbacks.
[Phoenix PubSub](https://hexdocs.pm/phoenix_pubsub/Phoenix.PubSub.html)
separates broadcast from those callbacks. The Erlang library
[Syn](https://hexdocs.pm/syn/syn.html) offers scoped groups and local
or distributed publishing. Neither group membership nor broadcast solves
per-view credit or mutation recovery. Retain the existing local notifier
and make [peer recovery](../cluster/README.md) optional. This comparison
covers interfaces only. No Phoenix or Syn workload was run.

## A separate front end

Use the [one-port example](../one_port/README.md) to learn the flow, then
the [board service](../../examples/board/README.md) for crash recovery.
These are the decisions for the findings in [#8](https://github.com/hegyessy/zev/issues/8).

1. **Listener and identity (A, 2).** Route upgrades through
   [the HTTP application](../../examples/board/src/board_routes.erl).
   Keep the browser on the configured origin and session. Mount the
   native socket separately on that listener. Use a join token there and
   bearer authentication for HTTP. Reuse the verifier and domain service.
   Never fall back from a rejected token to a cookie.
2. **Contract and recovery (4, 5, 6, 7).** Use [zev_api](../../apps/zev_http/src/zev_api.erl)
   for bearer parsing, guards and JSON errors. Preserve the HTTP status and
   distinguish conflicts from invalid input. Keep the [v1 wire format](contract.md)
   and legacy policy codes for existing clients. Opt into the board's
   [action codes](../../examples/board/README.md#websocket-v1-recovery)
   only when clients understand them. Budget connections and requests at the
   edge as well as in the app. A new incompatible format needs a new route.
   Keep application-specific authorization, validation, conflict resolution,
   history and retention in the host.
3. **Client and example (1, 3).** Copy the [ES module and declarations](../../apps/zev_websocket/priv/)
   or implement the protocol directly as [Node does](independent.mjs).
   Apply each snapshot before returning credit. After connection loss,
   check access, back off and rejoin. Recover only an ended slot if its
   siblings are healthy. For the durable service save the intent and key
   before sending. Query the [receipt](../../examples/board/src/board_store.erl)
   after uncertainty. Retry only identical input under the same key with
   fresh authorization. Read current state independently of the receipt.
4. **Defer further abstractions.** Revisit a generator, schema binder,
   generic receipt helper or shared limiter when another application
   demonstrates the same policy. Keep raw peer address handling at the
   trusted proxy boundary. Wait for a stable public protocol and independent
   distribution needs before adding a separate npm release or framework
   integration. These choices do not freeze v1 or promise event replay.

## Cost of a paused reader

Run `escript experiments/channels/fanout` after compilation. Four trials
rotate the modes with 31 running readers and one suspended reader.
The table uses 10,000 publishes per trial and the median of the four
per-run median publish times. All readers reached the last version.
The same executable checks a pending wakeup during a topic switch and
monitors the notifier through a restart.

| Notification | Publish (µs) | Paused mailbox | Paused process bytes |
| --- | ---: | ---: | ---: |
| Direct sends to known PIDs | 21.35 | 10,000 | 962,744 |
| Local pg lookup and sends | 21.83 | 10,000 | 962,816 |
| Local pg and drain on read | 21.38 | 10,000 | 962,816 |
| zev_events pending flag | 26.46 | 1 | 2,984 |

Draining after resume saved reads but left the same backlog. The flag
cost extra publish time and bounded queued invalidations during the pause.
This says nothing about arbitrary messages sent to the same PID.

## Matched local runs

From the compiled checkout, use Python 3 on macOS or Linux. Leave port
4484 free. Each case starts a fresh VM. The logs contain raw measurements
and the script prints resource totals for each case.

```sh
export ERL_FLAGS="+S 4:4"
out=$(mktemp -d)
for i in 1 2 3; do
  set -- channels-metrics live-metrics
  if [ "$i" = 2 ]; then set -- live-metrics channels-metrics; fi
  for trial do
    python3 experiments/channels/measure.py "$trial" "$out/$i" || exit 1
  done
done
```

Apple M2 Ultra, 24 cores, 64 GiB, macOS 27.4, OTP 28 with four schedulers,
Deno 2.9.10. Both drivers used loopback for 30 seconds with 96 players
moving at 5 Hz and 32 board readers including six writers each moving
one card per second. Each cohort waits for every client before its next
wave. Late starts count against the original 200 ms or 1 s deadline.
Metrics attach after join and stop before disconnect. Neither run uses
callback tracing. Live includes HTML and SSE processing in a headless
driver. WebSocket carries JSON. Neither driver measures screen paint.

Each cell below gives the median of three runs for each percentile in
milliseconds. Acknowledgement runs from send to the correlated reply or
Live acknowledgement on SSE. Convergence runs from wave start until the
commands return and all readers reach the target. Scheduled time starts at
the planned release of that wave. Each board run has only 30 waves, so
its p99 convergence is the slowest wave.

| Cohort | Ack p50 / p95 / p99 | Convergence p50 / p95 / p99 | Scheduled p50 / p95 / p99 | Range of convergence p95 |
| --- | --- | --- | --- | --- |
| WebSocket game | 5.18 / 6.83 / 7.32 | 33.32 / 36.99 / 38.19 | 35.66 / 39.41 / 40.58 | 36.88–37.35 |
| Live game | 17.77 / 22.35 / 24.30 | 45.76 / 48.55 / 50.23 | 48.21 / 51.29 / 52.54 | 48.48–48.85 |
| WebSocket board | 9.62 / 13.20 / 14.40 | 13.48 / 15.71 / 16.23 | 16.22 / 18.38 / 19.09 | 15.62–16.46 |
| Live board | 21.27 / 28.19 / 29.38 | 22.03 / 30.16 / 30.37 | 30.74 / 33.42 / 34.10 | 29.80–30.34 |

All six runs completed 14,400 game inputs and 180 card moves, ending at
board version 186. No lost or extra commands, retries, reconnects or
missed deadlines. Both paths drained all connections, streams, players
and subscriptions. Superseded intermediate views can be skipped.

| Per-run range | WebSocket | Live |
| --- | ---: | ---: |
| CPU seconds, driver and server | 9.48–9.91 | 19.99–20.51 |
| Peak child RSS (MiB) | 98.06–98.73 | 168.64–172.38 |
| Sampled peak VM memory (MiB) | 58.62–58.73 | 112.18–115.88 |
| Largest sampled mailbox (messages) | 71–85 | 31–32 |
| Received payload bytes | 3,293,382 | 49,135,901–49,260,821 |
| Local publications / combined notifications | 180 / 3,870 | 29,790–29,856 / 3,955–4,020 |
| Mean publish time (µs) | 33.58–36.47 | 1.18–1.25 |
| Mean first publish to subscriber rearm (µs) | 2,543–2,740 | 498–504 |
| View or render calls | 16,290 views | 29,610–29,676 renders |
| Mean view or render time (µs) | 859–880 | 881–899 |
| Mean delivery observation (µs) | 2,924–2,987 to seen | 227–235 to SSE write return |

To diagnose a delay, check `late_ms` for driver backlog, then compare
`publish_us`, `wakeup_us` and `queue_messages` in the metrics snapshot.
The rearm wait includes scheduling, batching and credit. Here at most
one message remained at rearm. The broader queue sampler examines domain
owners, notifier processes, registered socket and channel processes and
Live workers about every 20 ms from startup. It can miss spikes. RSS is
the largest child peak, not a sum. Client bytes count WebSocket JSON
or SSE data lines, excluding transport framing and HTTP request traffic.

Check render and view counts before attributing time to delivery. The
game uses its own wakeups. Live also publishes rendered updates, so
publication counts have different denominators. A successful SSE write
returns before client application, whereas the channel measures credit
returned by its driver. Timings overlap. Do not add these means or use
them as equivalent delivery acknowledgements.

The JSON clients converged faster and used fewer bytes in this local mix.
Neither path improved deadline success or final correctness over the other.
This workload changes representation and client processing along with
transport. It cannot establish a benefit from moving Live to WebSocket,
a hosted capacity limit or a multi-node latency guarantee.
