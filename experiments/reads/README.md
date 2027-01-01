# Keep typing during a slow read

This local experiment pairs a ticket search with a service latency report. It borrows the
[shared account](../collections/inbox.erl) and [Pulse](../commons/pulse.erl)
scenarios. Both run in separate components on a single Live page.
All modules in this directory are experimental.

## Try it

From the repository root with OTP 28 and rebar3, run

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/reads/run
```

Open [the helper version](http://127.0.0.1:4496/helper). Submit
`slow` in the report. Search for `old`, then `new`. The report
continues while the search changes. The latest answer should show
115 tickets starting with #1, #8 and #15. Submit `new` in the
report for 1,000 samples with a 474 ms p95. Try `fail`, `timeout`
and Cancel, then run a fresh query. Press Return in the terminal
to stop. All data is synthetic. The two forms only read.

| Path | How the component responds |
| --- | --- |
| `/sync` | The callback returns with the result. Other events for that component wait. |
| `/otp` | The component keeps monitor references, pending input and capacity in its own state. |
| `/helper` | A [slot](latest.erl) handles the same bookkeeping. Search permits two jobs. Reports permit one. |
| `/replace` | One active job. Kill the previous worker on replacement. |
| `/drain` | Let the active job finish. Keep only the newest request waiting. |

Compare the branches in [reads.erl](reads.erl). All asynchronous paths
use the same [monitored Erlang processes](read_guard.erl). The component
keeps the view, query, access generation and loading or error state.
Each slot belongs to one process. Feed it ordinary `handle_info/2`
messages and retain the returned slot even when a superseded read
ends. Multiple application operations can use independent slots.
Do not give the worker a copy of the whole component.

## Inspect a slow region locally

After compiling, stop the regular server. From the repository root run

```sh
escript experiments/reads/run dashboard
```

Only this command loads the [read-only dashboard](dashboard/reads_dashboard.erl)
and its two loopback routes. Open the dashboard link printed in the
terminal. Keep that link private. The page removes its temporary key
from the address bar and sends it in a header for each sample. Reopen
the printed link after a reload. No key means no measurements.

1. The dashboard starts idle. Open the printed support desk URL in
   another tab. Expect one stream and two connected regions.
2. Type `burst` in the terminal. The demo publishes 100 events, pauses
   the report's render for 1.8 seconds and queues 32 test messages.
   Watch the report row turn amber. Live's own notifications and timers
   can add messages. Eight queued messages is this demo's warning level.
3. As the queue drains, watch **Mean render**. Expect about 1,800 ms
   for one sample, then a dash if no more renders finish.
   Close the dashboard and wait four seconds. Type `status` and expect `{"observing":false}`. Type `stop`
   to exit.

All viewers share at most one sample per second. If another process
already owns the counters, the dashboard reports them as unavailable.
Active streams count supervised Live documents. The table sums memory
and pending messages by region across connected tabs. Short spikes can
fall between samples. [zev_metrics](../../apps/zev_channels/src/zev_metrics.erl)
counts publish calls and successful renders across the node, including
previews. The mean covers completions in the displayed interval.
The dashboard polls plain HTTP and creates no Live stream. It shows
no message bodies, form values, session identifiers or process IDs.

From `tools/browser/`, run
`deno run --config deno.json --frozen -A ../../experiments/reads/dashboard/check.ts`
for the Chromium checks. Optionally append an existing directory to
save desktop and narrow screenshots.

### Share the counters with another tool

Before opening the printed link, type `attach` at the dashboard terminal.
That process now owns the node's counters. Open the link and expect
**Unavailable** with dashes for the measurements. Type `detach` in the
terminal to let the next poll begin a new observation. A second `detach`
while the dashboard is observing returns `{"error":"not_owner"}`.
Neither viewer can reset another process's observation. Closing the last
viewer releases the dashboard's observation after three seconds without
a new sample. The test checks eight concurrent requests against one cached
sample, including a burst that belongs in the next interval.

For a slow region, compare queue growth with completed renders. During
the pause a rising queue and no completed render can coexist. Use
[the standalone metrics example](../../examples/metrics/README.md)
to distinguish slow data access from a slow subscriber without a page.
[Phoenix LiveDashboard](https://hexdocs.pm/phoenix_live_dashboard/Phoenix.LiveDashboard.html)
also supports searching processes, inspecting supervision trees and
charting telemetry. This example limits inspection to the two known
region types and numeric totals. Keep it local and out of production.
The HTTP response test checks the field names and numeric values even
for fields the page does not display.

### Read the dashboard

| What to look for | Desktop | Narrow |
| --- | --- | --- |
| Idle · No Live page is open. | [1200 px](dashboard/screenshots/idle-1200.png) | [390 px](dashboard/screenshots/idle-390.png) |
| Overloaded · The report queue grows while search stays clear. | [1200 px](dashboard/screenshots/overloaded-1200.png) | [390 px](dashboard/screenshots/overloaded-390.png) |
| Active · The queue drains and the completed render appears in the mean. | [1200 px](dashboard/screenshots/active-1200.png) | [390 px](dashboard/screenshots/active-390.png) |
| Disconnected · Check the server and reopen the printed link. | [1200 px](dashboard/screenshots/disconnected-1200.png) | [390 px](dashboard/screenshots/disconnected-390.png) |

## Reproduce the checks

Use Deno 2 with the repository lockfile. Install the two browsers once.
Stop the interactive server first. Set `PORT` to another free port
if needed. Run the following commands sequentially from the repository root.

```sh
escript experiments/reads/run test
escript experiments/reads/run pool
cd tools/browser
deno task browsers
deno check --frozen ../../experiments/reads/*.ts
deno lint --config deno.json ../../experiments/reads/*.ts
deno fmt --config deno.json --check ../../experiments/reads/*.ts
deno run --config deno.json --frozen -A ../../experiments/reads/faults.ts
deno run --config deno.json --frozen -A ../../experiments/reads/stress.ts
deno run --config deno.json --frozen -A ../../experiments/reads/browser.ts
```

EUnit uses release messages to force inversions. The pool check opens a
temporary SQLite file, seeds one Commons card and runs 52 trials with
four connections. It removes that directory after the test. It needs
the SQLite driver built by rebar3 and a C compiler at build time.

The Deno probes each start their own loopback server. They emit one JSON object per case on
standard output. A failed assertion stops the run. Pass `smoke` after
`stress.ts` for two sessions. Full runs use a fresh session store per
cohort size. The browser probe uses a real shared stream, while the
protocol probe selects one component per session to isolate costs.

Only the escript's standard input controls account changes, crashes and
timing. The status command samples live process IDs and drops dead ones.
For repeatable local testing use the lab scripts. This fixture has no
production persistence, identity provider or database cancellation.
