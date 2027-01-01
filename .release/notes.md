# Ze'ev 0.14.0

Ze'ev 0.14.0 requires Erlang/OTP 28 or newer. An HTTP client and a
WebSocket subscriber can now work with the same record on one listener.
The [board walkthrough](https://hegyessy.github.io/zev-docs/docs/channels/#tutorial)
shows how to recover a committed move after losing the reply.

**Before upgrading from 0.13**

- Review front matter over 24 KiB and summaries with more than 1,664
  columns. Check code that matches template, static export or tracker
  errors. Custom stores must handle an empty `in` filter.
- If logout returns 409, reload the current session before offering
  sign-out again. A concurrent renewal may have signed in another user.
- Check custom session stores against the shared contract tests. As in
  0.13, `revoke` must return `{error, conflict}` for a missing or expired
  key and `ok` only when it removes a live key. Logout relies on this.
- Check `SESSION_DATA_DIR` if you use durable Supabase web sessions. For
  non-ASCII names on a UTF-8 runtime, stop the node, confirm the mount and
  back up the entire Mnesia directory and the token key separately. The
  old version treated UTF-8 bytes as individual characters. If the old
  directory exists, move the verified database offline to the intended
  unused path and update any shared local account settings. If both paths
  exist, reconcile them offline first. Keep the runtime filename encoding
  unchanged. ASCII paths and Latin-1 filename mode keep their byte paths.
- If you match exact replies, handle `{error, forbidden}` for channel
  requests from a process other than the owner and `{error, timeout}`
  when the development watcher cannot answer `zev_dev:status/1` in time.
- Handle `{error, unavailable}` when subscribing and refresh state after
  an uncertain write. Use a durable operation key to retry the same
  command. The example board assumes one application node.
- For Git-based upgrades, check repository access without interactive
  prompts. Update the CLI and app packages together to use the generators.

**Changes in 0.14.0**

- **Template mistakes name the file and the value.** A missing template file,
  a syntax mistake or a missing partial used to surface as a bare `badmatch`
  or as the Mustache library's own terms, reported against whichever template
  included the broken file. `zev_mustache:load/2` now raises
  `{template_file, Name, FileReason}` or `{invalid_template, Name, Reason}`
  for the file that holds the mistake, and the startup message explains both.
  A value that is not UTF-8 raises `{template_value_not_utf8, Path}` with the
  path to the value. The atom `undefined` is now falsy and prints nothing,
  like `null`, where it used to print the word `undefined`. If you catch
  template load errors, match the new shapes; if a template relied on
  `undefined` being truthy, pass `true`.

- **Requests that differ only in spelling are treated alike.** An origin
  written with its default port, such as `https://app.example:443`, now
  matches `https://app.example` in session, CSRF and CORS settings and in the
  Supabase callback origin, where it used to be rejected as a different
  origin. A query string or form body with an empty pair, such as `?a=1&`, no
  longer produces an empty key. An empty `PORT` environment variable counts
  as not set. `zev_test:origin/1` returns the origin without a default port.

- **Logout returns 409 if a live session changes identity or disappears.**
  If sign-in, sign-out or expiry retires the ID after logout loads it,
  the response leaves the cookie alone. If the ID was already missing
  at load time, logout clears the stale cookie and succeeds. This cannot
  revoke a session created by a separate sign-in.

- **A failing `early_error_headers` callback keeps the original answer.** When
  that callback raised, a 413 or 408 turned into a 500. The response now keeps
  its status without the extra headers, and a log report names the callback
  and the exception class, not the request.

- **An empty list in a filter matches no rows.** `{Field, in, []}` returned
  `{error, invalid_query}`, so every caller had to test for an empty list
  first. It now returns no rows from `all`, `page` and `summarize` on every
  adapter. Code that relied on the error to detect an empty list gets
  `{ok, []}`. A custom adapter that interprets filters itself now receives
  the empty list.

- **A stray message no longer ends a connection pool.** An unknown call to a
  `zev_pool` process returns `{error, invalid_request}`, where it used to end
  the pool and its connections. A summary wider than 1,664 columns returns
  `{error, invalid_query}` on every adapter; SQLite used to accept up to
  1,999 `select` entries and answer `{error, unavailable}` beyond that.

- **A backup of a database in use says so.** `zev db backup` and
  `zev db restore` print `Database busy. Stop other database users before
  retrying.` when another connection holds the source, where they used to
  report failed integrity checks.

- **Crash reports no longer print secrets, presence data or routes.** Three
  calls raised `function_clause` with their arguments in the stack trace.
  `zev_env:reveal/1` with anything but a secret now raises `invalid_secret`.
  `zev_tracker:next/2` with a tracker epoch below the stream's raises
  `stale_epoch`. `zev_router:match/3` with a method that is not a binary
  answers `not_found`, `{method_not_allowed, Methods}` or
  `{error, bad_path}`. The `zev_events` notifier redacts every field of its
  status, stops with `{shutdown, membership_unavailable}` when its process
  group is lost, and is marked sensitive, so its queued requests cannot be
  read or traced. Update code that caught `function_clause` from these calls
  or matched the notifier's exit reason.

- `zev_env:from_file/1` loads a `.env` file that begins with a UTF-8
  byte-order mark, as some Windows editors write.

- **A static export accepts an empty output directory and names the page in
  its errors.** Exporting into an existing empty directory used to fail with
  a `badmatch`; it now works. A directory that holds anything other than a
  previous export is refused with `{not_a_previous_export, Path}` and left
  untouched. A percent-encoded link to an exported file, such as
  `/assets/icon%402x.png`, passes at render time as it already did in
  `validate/1`. Validation errors carry the page's URL:
  `{unsupported_export_element, Url, Tag}`,
  `{unsupported_export_attribute, Url, Name}` and
  `{duplicate_html_id, Url, Id}` replace the two-element and bare-atom forms.
  A malformed entry raises `{invalid_export_path, Path}` or
  `{invalid_export_entry, Position, Expected}`. Update code that matches the
  old shapes.

- **Asset verification names the stray file.** `zev_asset_manifest:verify/2`
  reports a file the manifest does not list, including hidden files such as
  `.DS_Store`, as `{unexpected_file, Path}` and stops at the first one. An
  extra file used to give `inventory_mismatch` or `{invalid_path, Path}`.

- **Live reload recovers from a stuck build and reports its own problems.**
  Under `zev server`, a `rebar3` compile that runs longer than three minutes
  is stopped and reported as timed out; edit a watched file to retry. An app whose
  clean compile takes longer than that will meet this deadline. Stopping the
  watcher also stops a running `rebar3`. `zev_dev:start/3` names an option
  mistake with `{invalid_option, dev, Key, Reason}` and returns
  `{error, {not_started, App}}` when the application is not running.
  `zev_dev:status/1` returns `{error, timeout}` when the watcher is busy,
  where it used to exit its caller. A file that stays unreadable is logged
  once, not twice a second.

- **Live reload looks only at the project's own files.** The reload script is
  inserted before the page's real closing `</body>` tag, not inside an inline
  script or comment that mentions one. A file named `rebar.config`,
  `rebar.lock`, `tailwind.config` or `*.app.src` elsewhere under `src`,
  `include` or `priv` is an ordinary file and no longer pauses reloading. In
  an umbrella project, editing the application's own `rebar.config` now asks
  for a restart.

- **The CLI refuses unsafe input and explains its failures.** `zev registry`
  refuses an app whose `bin` folder or launcher is a symbolic link, where it
  used to write through the link. Names, route paths, versions, hashes and
  the Supabase URL are refused when they end in a newline; trim command
  output before passing it. `zev upgrade` gives the Git tag listing 15
  seconds, never prompts on the terminal, and says whether Git timed out or
  needs credentials. `zev upgrade` and `zev registry` say whether
  `repo_public_key` is malformed, the registry answered with something that
  is not an index, or the signature does not match. A failed upgrade says why
  in plain words; if a file cannot be restored it restores the rest, names
  the ones it could not, and saves their original content with the command to
  put each back.

- A folder named `.zev` above your working directory no longer stops `zev`
  from working; only a `.zev` file marks an app. `zev add sessions`,
  `zev add live` and content setup edit a config map written with a space or
  comment between `#` and `{` correctly.

- **A percent sign in a Markdown link no longer fails the load.** A link or
  image address with a `%` that is not part of an escape, such as
  `/sale?label=50%off`, raised an uncaught throw that failed the whole
  collection. The link is now kept and the `%` is written as `%25`. An escape
  that is not UTF-8, such as `/caf%E9`, raises
  `{invalid_markdown_url, Start}`.

- **Front matter limits and errors say what is wrong.** The front matter size
  limit is now 24 KiB (24,576 bytes). The documented 64 KiB was not
  reachable: the decoder's memory limit stopped ordinary YAML from about
  28 KiB and reported `{frontmatter_decode_failed, killed}`. Files with 24 to
  64 KiB of front matter that loaded before, mostly long text blocks, now
  fail with `frontmatter_size_limit`; move long text into the body. A decoder
  that exceeds its memory limit raises `frontmatter_memory_limit`. Invalid
  UTF-8 raises `{invalid_frontmatter_utf8, Line}`, a control character
  `{invalid_frontmatter_character, Line}`, and text after a `...` or `--- `
  marker `{unsupported_frontmatter_yaml, multiple_documents, Line}`. The
  Markdown and front matter workers stop when the process that started a load
  is killed.

- Channel workers and WebSocket processes suppress tracing and mailbox
  inspection to protect private topics, identities and client messages.
- Invalid UTF-8 chunks in compiler output no longer interrupt development
  or Tailwind builds. The console shows a placeholder for those chunks.

- Upgrade and doctor cap subprocess output at 8 MiB per check.
  The watcher waits for compiler exit before retrying. Tailwind
  cancellation also waits for exit. A superseded CSS build no longer
  reports a failure.

- Supabase web sessions refuse ambiguous legacy paths at startup with
  `directory_conflict`. See `zev_supabase_web:start_storage/1` for migration steps.

- A channel request from another process now receives `forbidden` instead
  of waiting for a timeout. Invalid non-atom join errors become `unavailable`.

- PostgreSQL schema operations preserve the first error and close the
  connection when a rollback also fails.

- The board returns JSON `capacity` for HTTP 429 during a full socket handshake.

- Channel startup reports the name of an invalid subscriber limit without
  its value. A timed-out subscription now returns `{error, unavailable}`
  and cancels only that attempt, so the caller can retry.

- The board shares a per-editor move limit across HTTP and WebSockets.
  Operators can inspect aggregate pool and admission counts locally.

- Board readiness now checks access to the receipt table as well as the
  card.

- The channels guide and bundled app skill cover HTTP moves, browser
  subscriptions and receipt recovery with the durable board.

- `zev add channels` wires the channel runtime. `zev g channel NAME` and
  `zev g api NAME` generate routes, handlers and EUnit coverage.

- `zev_api` adds opt-in JSON errors, session and bearer guards. Supabase
  routes can select `errors => json`, and listeners accept `early_errors => json`.
  The board accepts bearer reads and idempotent moves over HTTP.

- `zev_websocket:assets/0` supplies a dependency-free JavaScript client
  with named subscriptions, bounded reconnects and explicit unknown
  outcomes for unanswered commands. TypeScript declarations ship in `priv`.

- WebSocket routes can select `close_codes => actions` for separate
  protocol, access, deadline and rate-limit failures. Existing routes
  keep the original 1008 policy code.

- The [durable board](https://github.com/hegyessy/zev/blob/v0.14.0/examples/board/README.md) recovers committed moves
  across restarts with SQLite or PostgreSQL and server-side sessions.

- An experimental WebSocket route can share a Cowboy listener with HTTP
  and reuse a signed-in browser session. Standalone clients still join
  with a token. Plain requests to the upgrade helper receive 426 with
  the WebSocket Upgrade header. See the [one-port board](https://github.com/hegyessy/zev/blob/v0.14.0/experiments/one_port/README.md).

- A pool releases an unclaimed connection when an immediate checkout times
  out.

- Live keeps serving connected pages when its registry receives an
  unexpected call. The notifier declines subscriptions from other nodes.
- Channels reject windows beyond the timer limit at join. A WebSocket
  response with duplicate JSON keys ends the affected membership, just
  like other responses that cannot be encoded.

- Upgrade checks for linked configuration and lock files even in a dry run.
  Rollback checks each destination again before writing.
- Asset verification checks file sizes before reading and hashes large files
  in chunks.

- Invalid Tailwind versions now report a configuration error.

## Upgrade

From the app directory, run `bin/zev upgrade 0.14.0 --dry-run`, then `bin/zev upgrade 0.14.0`. The command updates every direct Ze’ev package, refreshes the lockfile and runs the app's tests. Review and commit `rebar.config`, `rebar.config.script` when present, and `rebar.lock`. Updating Homebrew only upgrades the global CLI.

Apply any configuration or data steps described above, then restart development servers and rebuild packaged releases. See the [upgrade guide](https://github.com/hegyessy/zev/blob/v0.14.0/README.md#upgrade-an-app).
