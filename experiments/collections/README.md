# Keep a draft while someone moves a ticket

This lab uses the same
`zev_live:rows/3` that applications can call. The [Commons board](../commons/board.erl)
uses ordinary rendering for fewer than 16 cards and one keyed list per
lane for larger boards. The [support inbox](inbox.erl) has one list and
a synthetic account whose access changes during a session.

## Run locally

From the repository root, use OTP 28, rebar3, a C compiler, Deno 2
and Python 3. Choose an unused port. Install the browsers once and
run one workload at a time.

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
(cd tools/browser && deno task browsers)
export PORT=4497
collections_trial() {
  python3 experiments/collections/run.py "$@"
}
collections_trial live test
collections_trial live sparse
collections_trial live inbox_stress
STAMP=none collections_trial live inbox_stress
collections_trial live burst
collections_trial live paced
collections_trial live mixed
collections_trial live browser
collections_trial live scroll
collections_trial live faults
```

For a control, replace `live` with `html` except for `faults`. Both
modes use the same Live library, Unicode splice and browser client.
`html` uses a list comprehension in a temporary copy of each renderer.
`STAMP=none` removes the inbox version from its parent element. The
revisions on each ticket and the independent checks remain.

The server listens on loopback and uses a disposable database. The
driver controls inbox writes over the server's standard input. The
[runner](run.py) copies the experiment and driver into a temporary
directory. It adds instrumentation to the browser asset for `browser`
and `faults` only. It never installs a changed library or writes the
developer's board. See the optional DOM experiments below. Timed workloads print one JSON record per line.

| Workload | Expected result |
| --- | --- |
| test | Identical board HTML across edits under both roles and correct inbox access |
| sparse | Six edits per wave across 160 cards, 65 sessions, final order checked against fresh visits |
| inbox_stress | 2,600 measured views followed by reset, downgrade and another edit |
| burst | 64 creates, 64 independent moves, one winner and 63 conflicts on one card |
| paced | 256 sessions for 30 seconds with a shared clock, then no remaining subscriptions |
| mixed | 36 Chromium contexts across three applications for ten rounds |
| browser | Chromium and WebKit keep a draft while editing, then discard it on removal or loss of access |
| scroll | The offset remains stable through two animation callbacks after a focused move |
| faults | One remount for a gap, overlapping copies or missing source, none for old frames or local DOM changes |

## Use the same approach in a component

Read the authorized tickets in display order. The first argument
identifies a list and its audience. The key identifies a row within that
list. The row renderer escapes the text before the result becomes trusted
markup in the surrounding template.

```erlang
Items = [{N, Row} || #{id := N} = Row <- Rows],
zev_html:raw(zev_live:rows({inbox, Role}, Items,
    fun(Row) -> zev_html:render(ticket(Row)) end)).
```

Move the last ticket to the front by changing the order. Delete it by
omitting it. Keep its DOM ID stable across moves. Never recycle a key
or DOM ID for an unrelated ticket. Include every display input, such
as localized labels and available actions. A real application with
multiple accounts should distinguish the workspace, viewer and current
permission grant in its scope. Check visibility before rendering.

## Compare browser reconciliation

Run the client study from the repository root, using the port and shell function above.
The regular timing test runs 24 board moves and 40 inbox edits after
four warm-ups per app. Repeat it three times. Each run prints one JSON
record per browser. Use the following probes separately.

```sh
PROFILE=1 collections_trial live browser
SUSTAIN=1 collections_trial live browser
TOUCH_FORMS=1 collections_trial live browser
collections_trial live contracts
deno run -A --config tools/browser/deno.json --frozen experiments/collections/parser.ts
deno run -A --config tools/browser/deno.json --frozen experiments/collections/context.ts
```

`PROFILE` times nine steps of each update. `SUSTAIN` runs 240 inbox edits
in one page. `TOUCH_FORMS` adds a controller that reads each incoming
form's ID. The contracts run includes Zev's browser tests, ownership
checks and random lane changes. The last two commands isolate the parser
and check markup policy handling.

## Repeat the constrained browser test

On an Apple silicon Mac with Apple container running, use the same
repository root and setup. Prepare a new temporary directory with
the recorded synthetic stream, the clients from `main` and your working
copy, and the Playwright driver.
The image below matches the pinned driver. No session cookies, host
directories outside the test directory or live server are needed in the guest.

```sh
lab=$(mktemp -d)
lab=$(cd "$lab" && pwd -P)
collections_trial live frames > "$lab/frames.jsonl"
cp experiments/collections/memory.cjs "$lab/"
driver=$(cd tools/browser && deno eval --frozen 'import {createRequire} from "node:module"; console.log(createRequire(import.meta.resolve("playwright")).resolve("playwright-core"))')
cp -R "$(dirname "$driver")" "$lab/playwright-core"
(git show origin/main:apps/zev_live/priv/zev-morph.js && printf '\n;\n' && git show origin/main:apps/zev_live/priv/zev-live.js) > "$lab/base.js"
(cat apps/zev_live/priv/zev-morph.js && printf '\n;\n' && cat apps/zev_live/priv/zev-live.js) > "$lab/final.js"
image=mcr.microsoft.com/playwright:v1.63.0-noble
for engine in chromium webkit; do
  for arm in base final; do
    container run --rm --network none -c 2 -m 384M --progress none \
      --mount "type=bind,source=$lab,target=/lab,readonly" -w /lab \
      "$image" timeout 145 node memory.cjs "$engine" "$arm"
  done
done
```

Each guest checks that swap is off. Expect 1,000 edits in order,
a surviving draft, 120 final tickets and zero out-of-memory kills.
Compare `peak` in bytes for the whole control group, which includes
the driver and file cache. Repeat with the arm order reversed and
with `768M`. For a longer test, replace the capture command with
`collections_trial live frames 3000 > "$lab/frames.jsonl"` and rerun
at `384M` and `512M`. Progress goes to standard error every 250 edits.
Keep it even if a run times out. A completed run writes one JSON record
to standard output. Delete the temporary test directory when finished.
