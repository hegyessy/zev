# A shared board and two editor rooms on two servers

Run both servers on one computer.
Deno starts actual Erlang VMs and network clients, submits edits, checks
what every client sees and stops the servers. No browser windows or
external services are needed. The shared logic lives in two optional packages. Try
[each on its own](../../examples/peers/README.md) without a web server.

## Run a small check

Start in the repository root with Erlang/OTP 28, rebar3, a C compiler for
SQLite and Deno 2. The runs used Deno 2.9.10. Use a private development
machine. Clients have temporary credentials, loopback traffic is clear text,
and the controller deliberately kills its own child VMs in the fault test.

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/cluster/run test
cd tools/browser
deno test --config deno.json --frozen ../../experiments/cluster/room_test.ts
cluster_trial() {
  deno run --config deno.json --frozen --allow-run=escript \
    --allow-net=127.0.0.1 --allow-write ../../experiments/cluster/"$@"
}
cluster_trial board.ts board 24 3
cluster_trial presence.ts presence 32 1
cluster_trial faults.ts
```

Expect EUnit to pass. Ignore server startup notices on stderr. The first
JSON result has 18 commits and version 24. The second has 32 tabs across
two rooms. The fault test prints board, presence and lost-update recovery times
after checking the actual client views. A failed assertion exits nonzero.
Each invocation uses a fresh temporary directory. Keep the function in
the same terminal and stay in `tools/browser` for the larger trials.

```sh
for repeat in 1 2 3; do
  for clients in 128 256 512 1000; do
    cluster_trial board.ts local "$clients" 60
    cluster_trial board.ts board "$clients" 60
  done
done
for tabs in 64 256 512 1024; do
  cluster_trial presence.ts local "$tabs" 3
  cluster_trial presence.ts presence "$tabs" 3
  cluster_trial presence.ts presence "$tabs" 3 one
  cluster_trial presence.ts local "$tabs" 3 drain
  cluster_trial presence.ts presence "$tabs" 3 drain
done
```

The default run leaves one tab per user spread across both servers.
`one` measures an idle second and five moves by the same person in red.
`drain` puts all surviving tabs on one server in the split run.

To trace one card move, stay in `tools/browser` and run
`cluster_trial metrics.ts`. It waits for the Live reader to see version 7,
holds a WebSocket acknowledgement for 40 ms and checks both clients against
the server. Expect two publications, four wakeups, one render and one
channel acknowledgement. Closing and reopening the Live stream verifies
a fresh initial view. The final output includes `syncs: 1` and `closed: 3`.

Run `cluster_trial board.ts board 128 60 observe` to measure a split
board under load. Each server starts its own observation after clients
join and returns its totals under `metrics` after the last wave and
its acknowledgements, before validation and cleanup. Convergence timing
stops as soon as every client sees the target version. A pending
notification may still deliver that same version again. The probe waits
for server and client WebSocket bytes to agree before saving the sample. Omit `observe`
to leave measurement disabled. See the [reading guide](../../examples/metrics/README.md).

Run one command at a time. The large tests need enough open files for the
clients and servers and can move hundreds of megabytes through loopback.
The JSON includes counts at startup, under load and after disconnect.
`local` runs one VM without a peer or discovery. The two-server modes
use one VM per site, with a private TCP connection between them. Both
features run together in the second fault scenario.

## Compare shared reads

After the small check, stay in `tools/browser` and use the same
`cluster_trial` function. Move six different cards at once every 100 ms
for 60 bursts. Compare how long it takes all 1,000 readers to catch up.

```sh
for strategy in base cache group both; do
  cluster_trial board.ts local 1000 60 observe "$strategy"
done
```

Expect 360 accepted changes and final version 366 in each run. Replace
`local` with `board` to put half the readers on a second VM. Replace
`observe` with `plain` to leave the observer off.

| Strategy | Where readers get the board | When the writer notifies readers |
| --- | --- | --- |
| `base` | Call the board process | Each commit |
| `cache` | Look up a shared snapshot | Each commit |
| `group` | Call the board process | Once for edits already waiting together |
| `both` (lab default) | Look up a shared snapshot | Once for edits already waiting together |

The [board](../commons/board_store.erl) and [desk](cluster_desk.erl) use
`zev_batch:new(mailbox)` to group writes that reach the owner together.
The immediate strategies use `zev_batch:new(0)`. Both keep the same
message handling and reply to each command. The desk tracks the affected
audiences itself and publishes permission changes immediately.

Compare `convergence_ms.p95` and `settled_socket_bytes` with observation on.
The 992 WebSocket clients need at least 59,520 updates in total.
`duplicates` counts updates that repeat the version the client already has.
`advances` counts updates to newer versions, including partial progress
through a burst. The other eight clients use Live.

## Try a larger board

Use the `cluster_trial` function from [the small check](#run-a-small-check)
in `tools/browser`. Give the board 160 cards, the limit in Commons.
Move six cards every 100 ms. `spread` rotates the six targets through
the board. `hot` keeps moving the same six. Omitting both trailing
arguments keeps the original six-card workload.

```sh
for strategy in base both diff delta; do
  cluster_trial board.ts local 128 60 observe "$strategy" 160 spread
done
cluster_trial board.ts board 1000 60 observe delta 160 spread
cluster_trial board.ts local 1000 60 observe delta 160 spread lag
cluster_trial board.ts local 1000 60 observe since 160 spread lag
cluster_trial board_faults.ts
cluster_trial board_faults.ts since
```

Expect final version 520 after 360 commits. Each run checks the
reconstructed boards against a separate SQLite connection, as well as
the Live pages and cleanup. The fault check withholds credit from one
reader and severs the peer link. Expect final version 166. The slow
reader gets a full snapshot with `delta` or two changed cards with `since`.

The three extra strategies keep the same grouping and shared board as
`both`. Live still renders HTML. Each WebSocket joins with a full board.

* `diff` stores each card's last revision in the channel and scans
  the board on every update.
* `delta` keeps only the subscriber's version. Each server stores the
  changed cards since its previous announcement alongside the current
  snapshot. A different starting version falls back to a full snapshot.
  A fresh connection starts over.
* `since` also stores each current card with its last change number.
  When a reader is behind, the server selects cards newer than the
  reader's version without replaying old boards.

Add `lag` on a local run with a multiple of four bursts to withhold
credit from a quarter of the sockets. These clients catch up after
each fourth burst. Compare `full_fallbacks` with `catchup_ms` and
`settled_socket_bytes` for `diff`, `delta` and `since`. Without `lag` every
client must see the target version in every burst.

Only existing cards move during the run. Their IDs are contiguous and
their last change numbers come from the same transaction as the move.
The client rejects gaps and unknown or duplicate IDs. Deletion and
reordering would require a different contract.

## Try the support desk

Two workspaces have 16 tickets each. Agents see every ticket in their
workspace and can post replies and internal notes. Customer staff can
only read their own account's tickets and public replies. The
[desk](cluster_desk.erl) chooses the workspace and audience from a
server grant. The [channel](cluster_desk_channel.erl) accepts no
client-supplied role or workspace.

```sh
for strategy in base cache group both; do
  cluster_trial desk.ts 128 60 "$strategy" 2
done
cluster_trial desk.ts 1000 60 both 16
cluster_trial desk.ts 6 60 both 16
cluster_trial desk_faults.ts both
cluster_trial desk_churn.ts
```

Each burst posts two public replies and one private note per workspace.
With two customer accounts per site, each customer sees eight tickets.
With 16, each sees one. Each update advances only the versions of the
audiences allowed to see it. The driver checks every join and every
push, including intermediate versions, against its own expected data.
Expect 360 accepted commands. `builds` counts how many times the server
constructed a filtered view after setup. The cached strategies build
600 views, regardless of the number of clients. With just six writers,
no customers are connected. Use this case to measure the cost of
constructing views that nobody reads.

The fault test holds an agent's acknowledgement across a downgrade
and restoration. The old grant must still fail. The last command changes
128 grants among 1,000 connections. Expect 64 downgraded users to
rejoin as customers and 64 revoked users to be denied. Stale sockets
must close without delivering a second private note.

This is a local, in-memory application. All Erlang processes on the
server are trusted. Only the lab's private controller changes grants.
Closing an old membership cannot retract data already released to a
client.

## Follow an edit

1. [lab.ts](lab.ts) starts [run](run) on A before B. It assigns one
   increasing incarnation number per boot, a fresh peer secret, a
   separate Live invitation and a shared local database path.
2. A owns the [Commons board](../commons/board_store.erl). Only user 1
   on A can move cards. Changes use the revision on each card. A
   successful edit updates the shared snapshot before replying. The first
   edit queues a message to the writer itself, behind commands already in
   its mailbox. When that message arrives, the writer wakes one local
   relay and the local clients. Each edit still gets its own result.
3. [cluster_link.erl](cluster_link.erl) waits 2 ms to combine changes.
   It uses `zev_relay` to remember changes while a previous notification
   awaits acknowledgement. It sends the latest board version. B [reads the file](cluster_board.erl)
   once for a newer version, refreshes its cache and wakes its own
   subscribers. A separate one-second check repairs a missing wakeup.
4. Both [Live](cluster_live.erl) and [WebSocket](cluster_channel.erl)
   use local subscriptions. Live sessions need a grant. WebSocket
   clients join with temporary opaque tickets. A new join reads current
   state. No remote client identity or rendered HTML crosses the relay.

Each server keeps one version and its sorted card rows together in a
protected Erlang Term Storage (ETS) table. Only its owner can write.
Other processes on the VM can read the rows, so share only data common
to this board's audience. Session grants, edit permissions and rendered
pages stay separate. Revocation sends an immediate notification even if
the board has not changed. The table disappears with its owner. On
restart, the server loads the durable rows before serving the board.

## Follow a cursor

[cluster_presence.erl](cluster_presence.erl) uses `zev_tracker` to monitor
each local tab through its channel process. The server maps the ticket to an integer
user and builds the display name. Users 1–512 can join red, 513–1024
can join blue. Only an integer position from 0 through 1,000,000 can
change. No cursor touches SQLite.

The peer sends its complete local membership when the link opens.
After that, `zev_tracker:next/2` compares the latest local tabs with
the previous send. [cluster_delta.erl](cluster_delta.erl) translates
the packets to and from JSON. The receiving server uses `zev_replica`
to validate and apply each packet. New tabs carry their room, user and
initial position. Departures carry just a tab number. A cursor update
carries just that number and its position. Each peer has one frame in
flight. After 100 ms without changes the periodic renewal needs only a
boot number and a new sequence. A gap, even on a renewal, requests a
fresh snapshot in the acknowledgement. After 500 ms without fresh
evidence each side removes the other's tabs. Replayed frames cannot
renew the lease.

The WebSocket experiment now uses a different room payload. Update the
server and [room client](room.ts) together. The board and Ze’ev's socket
envelope stay unchanged. Here are three consecutive example states
for one viewer joining, moving and seeing another tab replace the first.

```json
[
  {"v":1,"full":[["1.7",9,"Editor 9",0]]},
  {"base":1,"v":2,"move":[["1.7",82]]},
  {"base":2,"v":3,"del":["1.7"],"add":[["2.1",9,"Editor 9",0]]}
]
```

Each tab key combines the origin's boot number with its local tab number.
The first cursor change opens a 2 ms window. A second cursor arriving
during that wait extends it once by starting a 20 ms batch. New membership
and already grouped peer traffic start a 5 ms window when idle. The room
issues one shared view per publication so a busy wave cannot exhaust
the history between two subscribers reading the same batch.

The room version is local to the server delivering the view. Each channel
remembers its last version. The room shares up to 16 recently issued
views across subscribers and computes a change once per baseline. A slow
viewer outside that window gets a new snapshot. Lease expiry also
discards old baselines so a reconnect starts with fresh identities. A client that cannot
apply a transition closes the connection and must rejoin.

## Keep the boundary explicit

Use only trusted loopback peers. The driver limits the experiment to 1,024
total tabs. Keep each room at or below 1,024 visible tabs across both servers,
including stale entries. Each tracker has a local limit of 1,024. Filling
both trackers with a single room can exceed the 65,536-byte WebSocket
limit and end subscriptions. A public app needs admission control across
servers or smaller views. The controller supplies secrets over
stdin. The socket handshake checks the connecting peer's secret.
This test has no TLS, discovery, failover, persistent permissions or
durable epoch allocator. Replace the test credentials and assign
exclusive writer ownership before any deployment. Apply permission
changes at each site and reload them before accepting traffic on restart.
A revoked Live grant can be renewed with a valid invitation.

SQLite is shared only on this host. For separate machines use a shared
transactional service with suitable read freshness. Do not mount the WAL
database over a network filesystem. The [SQLite WAL documentation](https://sqlite.org/wal.html)
explains the shared-memory requirement. No application in the Ze’ev
bundle starts these services.
