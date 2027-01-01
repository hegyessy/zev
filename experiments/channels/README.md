# A board and a game without a browser

This loopback experiment now uses [zev_channels](../../apps/zev_channels/src/zev_channels.erl) and [zev_websocket](../../apps/zev_websocket/src/zev_websocket.erl).
The two clients use HTTP, JSON and WebSocket. The server runs the same SQLite
board and game simulation as [Commons](../commons/README.md). Use disposable data. The test credentials grant roles
on this local server and the database disappears at shutdown.

## Run the acceptance checks

From the repository root run `experiments/channels/verify`. Use OTP 28, rebar3,
a C compiler, Deno 2, Node 26 and Chromium and WebKit installed via
`(cd tools/browser && deno task browsers)`. Leave port 4484 free. The script compiles
the checkout, builds two isolated consumers, checks one listener, pipes
temporary credentials to the independent Node client and exercises the socket,
Live bridge, multiplexing, slow readers and durable SQLite board. The quiet
interval takes over a minute. The lost-reply test deliberately ends a channel
callback after commit. Expect the corresponding error report.

The script clears the board test database settings for its children.
Run `escript scripts/test_postgres --board` separately for the disposable
PostgreSQL [recovery suite](../../examples/board/README.md).

## Try the clients

Start in the repository root with Erlang/OTP 28, rebar3, a C compiler for
SQLite and Deno 2. The measurements used Deno 2.9.10. Compile once, then start
the server in a terminal.

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/channels/run
```

The line beginning with `RESULT` contains a port and temporary tokens.
Leave this terminal running. In a second terminal in the same folder,
replace 54321 below with the port it printed.

```sh
deno run --allow-net=127.0.0.1 experiments/channels/play.ts 54321 board
```

Paste the **writer** token without quotes. The first board comes from HTTP.
Joining the socket topic refreshes it to cover changes since the HTTP read.
Type `1 doing`. Expect an acceptance and card 1 in the doing column. A
second client using the **reader** token sees the same move and cannot
edit. Try `rejoin` for a fresh board or `quit` to leave.

For the game use the same port and the writer token.

```sh
deno run --allow-net=127.0.0.1 experiments/channels/play.ts 54321 world
```

Type `east` five times, pressing Return each time. Your boat moves from zone
0 to zone 1. The map shows your position as `@` and the population of other
occupied cells as digits or `+`. Each new join starts a new boat. Type
`quit`. In the server terminal type `status` to inspect membership or
`stop` to finish. Only run this fixture locally.

## Run the experiments

From the repository root, run the commands below. Each Deno driver starts
and stops its own isolated server. `--quiet` adds a real idle interval
of about 77 seconds. Expect ten journeys and no remaining memberships.
The fan-out test writes 32 JSON records, each with one suspended reader.

```sh
escript experiments/channels/fanout
deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/journeys.ts --quiet
deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/load.ts
deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/load.ts --world 1024 --board 1024 --reconnect
deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/load.ts --world 0 --board 128 --writes 60 --seconds 6 --cards 128 --patch
deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/stream.ts 256 20 1 5 --spread
```

- `load.ts` waits for all readers after each wave, charging delays to the
  original schedule. Defaults are 96 players at 5 Hz and 32 board clients
  sharing six writes per second for 30 seconds. For the board comparison,
  run with and without `--patch`, then repeat both with `--window 12`.
  A full HTTP read checks the result. Reconnect closes the whole group,
  waits for cleanup and then opens the replacements together.
- `stream.ts` takes players, commands per player per second, zones and
  seconds. Each wave sends all players' inputs together without waiting
  for earlier replies. `--spread` distributes players across up to 49
  squares per zone. Without it, they share one square. The final east
  move makes an old view distinguishable from the final state. The client
  stops a run if more than 20 waves of requests are outstanding at dispatch.
- The API-only runner starts the packaged WebSocket adapter and SQLite.
  It checks that the bundle, Live, HTML and web libraries are off the code
  path. [The application](room_probe.erl) owns credentials, board conflicts,
  patches and movement. [The small wrapper](socket_probe.erl) serves HTTP
  previews and tracks WebSocket processes for the queue sampler.
  Run [the isolated consumers](../../examples/channels/README.md) to test
  each package without the umbrella.

For the optional Live checks, use the existing browser tool dependencies
and an available port (default 4484). Run from the repository root.

```sh
cd tools/browser
deno run --config deno.json --frozen -A ../../experiments/channels/live_compare.ts --bridge
deno run --config deno.json --frozen -A ../../experiments/channels/live_compare.ts
```

The Erlang reader sees versions 6 through 9. Live and WebSocket each
write once, then the socket writer loses a reply after commit. Live, the
Erlang reader, a second socket and a reauthorized writer agree on version 9.
A denied join discloses no snapshot and a stale write cannot advance the
version. All subscriptions drain after disconnect. The second
command runs the matched Live workload. Append `--profile` to that command
or to a four-argument `stream.ts` run to trace callback timings separately.
Tracing adds work. Avoid comparing its end-to-end numbers with untraced runs.

See the [protocol](contract.md).

## Check the boundaries

`deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/dual.ts`
uses two named memberships on the regular endpoint. Expect seven successful
game moves despite a suspended board, an unacknowledged update and a board
restart. At saturation, eight commands get individual results and the next
one gets `unavailable`. Rejoining recovers exactly the two committed moves.

For a client that shares no Deno driver code, use Node 26 from the repository
root. Start a fresh `escript experiments/channels/run` in another terminal.
Run `node experiments/channels/independent.mjs`, paste the single startup
JSON object without the leading `RESULT `, then send EOF (Control-D on
macOS). Expect a PASS line for the board and zone crossing. Stop the server.
The startup object contains local test credentials. Keep it out of logs.

## Compare local resource usage

See [the comparison and API decisions](RESULTS.md) for the paired
`channels-metrics` and `live-metrics` runs, the failure cases and the
difference between current state and history.

Use Python 3 on macOS or Linux with the other prerequisites above. Leave
ports 4472 and 4484 free. From the compiled checkout being measured, save
each workload's output and print one resource summary per run.

```sh
out=$(mktemp -d)
for trial in editor dashboard mixed matched board game; do
  python3 experiments/channels/measure.py "$trial" "$out" || break
done
```

The editor runs 120 reconnect waves. The dashboard switches six times
and the three-app mix runs for 30 seconds. The last three cases measure
the matched WebSocket trial, the 128-card patch trial and 768 players at
40 Hz. Each line reports user and system CPU seconds for all child processes,
elapsed seconds and peak child RSS in bytes. RSS is the memory resident
in RAM and the peak belongs to one process. It does not sum simultaneous
processes. Compare separate checkouts on the same machine, one at a time.
