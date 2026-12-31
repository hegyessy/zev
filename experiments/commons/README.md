# Commons

Try three independent experiments on one local Zev server. The apps share
the site shell and Zev Live. Each chooses how to order writes and update
its readers.

## Start the apps

Use the repository root with Erlang/OTP 28 and Rebar3 on the path.

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/commons/run
```

The terminal prints an editor invitation and a local address. Open
[Island crossings](http://127.0.0.1:4475/world). Set the `PORT` environment
variable if that port is in use. Press Return in the terminal to stop.
Only the board survives a restart. Use test data. The site binds to
loopback and uses development HTTP sessions.

- **[World](http://127.0.0.1:4475/world)** gives each connected tab a boat.
  Use the arrow buttons to visit the 16 sectors. Sail east five times from
  the start to reach Seal Sound. Each sector shows its local fleet. Other
  tabs in Lantern Bay see the departure. Returning west brings the boat
  back. If two boats share a square the number shows how many are there.
  A new connection starts a new voyage.
- **[Board](http://127.0.0.1:4475/board)** starts in read-only mode. Use
  the invitation from the terminal to enable editing for this session.
  A private window keeps a separate role. Add a task, move it and reload.
  When two people act on the same revision of a task, one move succeeds.
  The other person sees the new position and can decide whether to move
  the task again. A different task can move independently. The local
  SQLite file is `experiments/commons/data/board.sqlite`. Restarting
  retains cards and issues a fresh invitation by default. A single shared
  invitation is a demo permission model. There are no individual accounts.
- **[Pulse](http://127.0.0.1:4475/pulse)** follows simulated Edge, API
  and Jobs latency. Pick API to switch to that feed alone on the
  existing connection. The address changes to
  [the chosen feed](http://127.0.0.1:4475/pulse/api) so you can reload
  or share it. Total counts every request. The bars, peak and 95th percentile cover the last 48.
  A fresh connection takes a new snapshot. Earlier readings are not an
  audit log.

## Choosing the pieces

- [The map](world_map.erl) keeps boat positions with `zev_presence`.
  When a tab closes, `down/2` returns its last position. The map marks
  that sector for an update. `zev_batch` starts one 25 ms timer and the
  map sends one message to each reader who needs it. Neither helper
  needs a running Zev server.
- [The board](board_store.erl) publishes after a successful commit.
  [Its reader](board.erl) subscribes before its first read and acknowledges
  each notification **before** reading again. A write during that read
  can wake it again. No timer or application membership table is needed.
- [Each service](pulse_feed.erl) counts every sample, then uses
  `zev_batch` to delay publication. [The dashboard](pulse.erl) can move
  its subscription to a different set of feeds via `zev_events:replace/2`.
  It reads those feeds immediately. Even if a notification was already
  on its way, the next read uses the current selection.
- [The test setup](live.ts) adds board login and a short settling delay
  to the [shared probe](../../tools/browser/live.ts). The probe opens an
  independent cookie session for each client, reads a named region and
  waits for every mount before starting the workload. It closes streams
  when the test finishes or fails. Use the browser suite for UI behavior.

## Verify and measure

The following checks run their own servers and create fresh temporary data.
Stop the interactive server before using port 4475. From the repository root
run the commands one at a time.

```sh
escript experiments/commons/run test
escript experiments/commons/run bench world
escript experiments/commons/run bench board
escript experiments/commons/run bench pulse
```

Expect twelve passing EUnit tests and lines beginning with `RESULT` in the
three benchmark runs. The world uses up to 4,096 Erlang processes. The
board writes SQLite and reopens it. Pulse compares immediate publication
with 20 ms grouping. These measurements exclude HTTP and browser rendering.

With Deno installed, run the following from `tools/browser`. Use
`deno task browsers` first if the project's Chromium and WebKit are missing.
The drivers start a server on port 4484 by default, with isolated sessions,
a fresh test invitation and a temporary SQLite database.

```sh
deno test --frozen -A ../../experiments/commons/browser_test.ts
deno test --frozen -A ../../experiments/commons/switch_test.ts
deno run --config deno.json --frozen -A ../../experiments/commons/stress.ts
deno run --config deno.json --frozen -A ../../experiments/commons/mixed.ts
deno run --config deno.json --frozen -A ../../experiments/commons/paced.ts
```

Expect two passing browser tests and one subscription test. The latter
checks cleanup after a partial start, then switches 256 open dashboards
six times. Each burst should reach exactly 128. The other drivers print JSON. The
browser checks verify real clicks, two sessions, narrow layouts and a
server restart. They deliberately stop the map process. Expect supervisor
and worker reports, followed by a successful rejoin in both browsers.
Set `COMMONS_VISUALS` to an existing absolute directory to
capture PNGs. The stress driver checks revisions, scoped delivery, write
permissions and cleanup on Live streams. The mixed run uses 36 headless
Chromium contexts for ten waves. The paced run keeps 256 Live sessions
open on a shared 30-second schedule. Run these separately on an idle machine.
The drivers inject synthetic readings
through the test server's standard input. No HTTP control endpoint is needed.
