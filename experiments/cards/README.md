# Attach a file without blocking the shared card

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
