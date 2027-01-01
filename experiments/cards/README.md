# Attach a file without blocking the shared card

For the separate [board history example](#share-a-board-selection), open `/board`.

Use disposable files on a private development computer. Anyone who can
reach this loopback app can read the card and download its current file.
Every local visitor starts with edit access. Nothing here is durable.

From the repository root with OTP 28 and rebar3, run

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/cards/run
```

Open [the card](http://127.0.0.1:4498/) in two browser windows. Type a
new title without saving it. Pick a text file, JPEG, PNG or PDF. Activate
**Attach file** with Enter. The button focus moves to **Cancel**. Use
Space to cancel before the final check. Local transfers can be fast.
Try browser network throttling or use the test below to hold a chunk.
Save a title from the other window. The shared heading updates while
your draft stays put. Only **File attached** confirms acceptance.
Download the new version from either window.

Type `status` in the terminal to see pending transfers and staged files.
Try `lock` during a transfer to end write access, `unlock` to allow new
transfers, and `kill` to end the connected card components. Use `restart`
to discard the room and remount the connected card with a fresh key. Type `stop`
to exit and remove the private temporary directory. A hard VM kill can
leave that directory under `TMPDIR` or `/tmp`.

## Transfer policy

- The default is **25 MiB per file**. Set a positive whole number of MiB
  at startup, for example `CARD_MAX_MIB=100 escript experiments/cards/run`.
  Budget three times the configured size on disk for two staging slots
  and the current file. The room permits one transfer per connected
  component. Unfinished transfers expire after two minutes. Each 256 KiB
  request has a five-second deadline, so slower links may time out even
  within the size limit. Use moderate throttling for the demo.
- A session and a connected component own a transfer together. Each
  same-origin POST uses the browser middleware and CSRF header. The room
  admits a declared size, accepts exactly the next 256 KiB or remaining
  bytes, writes to a server-chosen path and acknowledges the byte offset.
  Room notifications carry no file data. Live displays the current
  attachment version and size. No framework upload setting changes.
- The last request checks the length, edit access and current session
  before replacing the file by rename. The last accepted replacement wins.
  Text must be UTF-8 without NUL. Image and PDF checks only recognize
  signatures. They do not establish safety or even a complete document.
  Use trusted fixtures. Downloads use a generated name and binary data.
  Each read specifies a random file ID so a version number reused after
  restart cannot mix two different files.
- The listener admits 48 connections and bodies up to 256 KiB. Live allows
  12 streams. Server reads and writes work a chunk at a time. The browser
  assembles a download as a Blob, so allow space for a full file there.
  Disk operations are serialized in this small demo. Slow storage can
  delay other room requests. Cancellation, rejection, owner death and
  timeout discard staging. Reconnect never resends a file or a write.
  A lost final response is uncertain. Check the current card before retrying.

## Which path to use

Ordinary Live multipart submits remain available for small files. Use
this separate chunked HTTP path when progress and cancellation matter.
[LiveView uploads](https://hexdocs.pm/phoenix_live_view/uploads.html)
also offer progress, cancellation and external storage. This example
keeps the transfer policy in the application.

For large objects or multiple servers, consider a direct upload to private
storage. Authorize a short-lived grant for a unique object, restrict its
size, verify the stored size and checksum, scan the content and recheck
access before publishing a reference. Expire abandoned objects and
incomplete multipart uploads. This removes the application server from
the byte path but adds provider-specific authorization and cleanup.
The example implements server uploads only.

## Verify

Run `escript experiments/cards/run test`. Then use Deno 2 from `tools/browser`.

```sh
deno task browsers
deno test --config deno.json --frozen -A ../../experiments/cards/upload_test.ts live_regions_test.ts
```

Expect the room tests and Chromium and WebKit journeys to pass. The tests
pause a chunk, cancel, compare a 4 MiB download byte for byte, reject
invalid input, interrupt a transfer and discard a successful final reply.
To refresh the captures, set `CARDS_SHOTS` to the absolute screenshots
directory when running the browser test.

| State | Desktop | Narrow |
| --- | --- | --- |
| Ready | [1200 px](screenshots/ready-1200.png) | [390 px](screenshots/ready-390.png) |
| Receiving | [1200 px](screenshots/progress-1200.png) | [390 px](screenshots/progress-390.png) |
| Accepted | [1200 px](screenshots/complete-1200.png) | [390 px](screenshots/complete-390.png) |
| Rejected | [1200 px](screenshots/rejected-1200.png) | [390 px](screenshots/rejected-390.png) |

## Share a board selection

Start the same server from the repository root with
`escript experiments/cards/run`. Open [the trail board](http://127.0.0.1:4498/board).
This is a separate in-memory example with eight cards. Its content is
independent of the single attachment demo at `/`.

1. Disable JavaScript and click **Done**, then **Clear the switchbacks**.
   The address ends in `/board?card=2`. Copy it to another window or reload.
   Both requests render the detail on the server. Back returns to the list.
2. Enable JavaScript and open `/board` again. Save one crew memo. Type
   another without saving. Choose **Open**, then open a card from the
   keyboard. Back restores the filtered list, the focused link and the
   previous scroll position. Forward returns to the detail. Your draft
   stays in the memo region. Type `stats` at the terminal to see one save.
3. Open card 1. Type `delete` in the terminal. The selection reports
   **Card removed** and a direct GET returns 404. Type `deny` to remove
   board access for everyone. A direct GET returns 403 and Live clears
   the memo and card data. Type `allow` to restore access. Restart the
   example to restore the deleted card.

### How the browser and server agree

- [The server](trail_board.erl) renders ordinary links first. With Live
  unavailable, selection remains ordinary GET navigation and memo editing
  is unavailable. A full reload reads the saved memo. Unsaved text stays
  only in the mounted document. It never appears in a shared URL.
- Once connected, [the browser](history.js) replaces the current entry
  when refining a filter and pushes an entry when opening a card or
  returning via **All cards**. The separate attachment demo, modified
  clicks and new tabs use normal navigation. No framework redirect or
  successful-submit replacement behavior changes.
- The selection has a dedicated Live region. A change event sends the
  canonical path and a fresh request ID. The server checks access and
  matches a fixed list of destinations on each read. A hidden region
  receives rendered results. Only the current ID can replace the visible
  selection, except that denial always clears it. Keep the mirrored markup
  to headings, text and links without IDs, forms or scripts.
- Back and Forward read the URL again. The last 32 remembered places live
  in the tab's memory. A new selection focuses the heading unless the
  user is editing the memo when the response arrives. A lost
  connection offers a normal reload link while reconnecting. Reconnection
  rechecks the current selection. The memo uses a different region and
  saves only on explicit submit. Access is checked again on each write.

[LiveView navigation](https://hexdocs.pm/phoenix_live_view/live-navigation.html)
distinguishes patching parameters on a mounted view from navigating to a
new one. Here the app owns the same-page policy for one finite set of URLs.
There is no general router or change to the Live protocol.

Run `escript experiments/cards/run test` from the root. From `tools/browser`,
run `deno test --config deno.json --frozen -A ../../experiments/cards/history_test.ts live_client_test.ts`
with the browsers installed as above. Expect Chromium and WebKit to pass,
including the delayed first response, interrupted selection, ordinary
navigation, saved memo count and existing replacement checks.

| Selection | Desktop | Narrow |
| --- | --- | --- |
| Board | [1200 px](screenshots/board-1200.png) | [390 px](screenshots/board-390.png) |
| Card and draft | [1200 px](screenshots/detail-1200.png) | [390 px](screenshots/detail-390.png) |
