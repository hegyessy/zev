# Field station

Two multiuser experiments run on one local Zev server. Start in the repository
root with Erlang/OTP 28 and Rebar3 on your path.

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/concurrency/run
```

Open [Survey notes](http://127.0.0.1:4472/) in two browser windows. Select
“Water” in one window. In the other, look for a colored guest label and a
highlight over the word. Take turns typing or run the automated multiuser
tests below. Changes sync automatically. Change
a heading with `# `, a subheading with `## `, or a list with `- `.
Other markup stays text. Open [Field log](http://127.0.0.1:4472/log)
for a second independent document.

Independent edits merge. Simultaneous insertions at the same point both
survive. When both people replace the same passage, the last replacement
accepted by the document process wins. If the response is lost, copy your
draft before reloading. Wait for **Synced** before leaving.

For one continuous edit, the browser names the characters to remove and the
character to the right. If those IDs survive, the room can accept the edit
even when another writer has changed the note. If an ID disappears, the
browser merges the latest note and tries again. Changes in several places
at once still use the original full-note request and version check.

The browser builds the preview from a snapshot and a short list of inserts.
Both editing and preview require JavaScript. Use the matching script and
server together. The editor draws up to 12 peer cursors in view, giving
priority to recently moved cursors. A count includes peers who have reported
a position even when their cursor is offscreen.

In [Poll](http://127.0.0.1:4472/poll), open one regular and one private window.
Each session gets one vote. Vote in each, then switch a vote from a second
tab of the regular window. Both choices update and the total stays at two.

Press Return in the server terminal to stop. These are public, in-memory
rooms on loopback. A restart clears the data. Each note holds up to 4,096
Unicode code points and 256 lines. The poll remembers up to 4,096 session
votes. Use test text only.

[The room](station_room.erl) records one cursor per connected process
with `zev_presence`. The first edit after a pause triggers an immediate
notification. `zev_batch:new(16, leading)` groups further notifications
until the next frame. Each edit still receives its own reply. The poll
uses the same code with a zero interval and keeps its voter data separate.

## Check it

Stop the server, then run the Erlang tests from the checkout root.

```sh
escript experiments/concurrency/run test
```

For browser checks, start the server again. In another terminal with Deno
and the project's Playwright browsers installed, run the following commands.
Use `deno task browsers` in `tools/browser` first if the browsers are missing.
The tests replace the text of both documents and cast votes.

```sh
cd tools/browser
deno test --frozen -A ../../experiments/concurrency/{browser,cursor}_test.ts
```

Expect the two-browser, eight-writer and crowded cursor tests to pass. For
measurements, restart with no browser tabs open.
