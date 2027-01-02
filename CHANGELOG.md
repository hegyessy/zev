# Changes

## Unreleased

## 0.16.0

Build [Folio](docs/site/priv/views/docs/folio-first.md), a collaborative Markdown notebook, in fourteen chapters. Start with a single note and add search, autosave, Live previews, shared editing, attachments and recovery. The final chapters rehearse a PostgreSQL restore and deploy an OTP release on Render.

The release checks build the tutorial from the displayed files and exercise two writers, loss of access and recovery. Existing Ze’ev apps need no code or database changes. The downloadable Folio checkpoints retain their original 0.15 dependencies.

## 0.15.0

The board example verifies PostgreSQL TLS during setup, recovery and fault tests. Run `escript scripts/test_postgres --board` for a disposable fixture or supply `BOARD_TEST_PG_CA` with your local test settings.

The core checks configured Mustache layouts and error templates at startup, requires binary GET paths and reports invalid static options under `static` with their documented keys. Renderer registration errors identify `views.engines` and collection conflicts identify `content.alias` without exposing supplied aliases. Fix missing templates before upgrading. Resource restarts return 503 while no snapshot is available. Static MIME matching ignores extension case and includes HTM and CSV. Route helpers now include `put/2`, `patch/2` and `delete/2`. Diagnostics link to the published guides and explain optional packages, content and export errors.

The CLI skips retired versions across direct registry dependencies, leaves unrelated `zev_` packages alone and flags framework pins in profiles before rewriting files. Launcher compilation reports warnings without halting.

- Tailwind rejects unknown configuration keys and consistently returns flat error messages.

- Content listings support offsets and tag membership and reject unknown fields. Collections validate renderer metadata, reserve URL fields for bound routes and reject whitespace in slugs. Adjacent assets now support ETag revalidation.

- Markdown option errors in `compile/2` and `prepare/2` now use `{invalid_option, markdown, Key, Reason}` for unknown settings, invalid flags and invalid front matter decoders.

- Static exports rewrite and check `formaction`, `cite`, `xlink:href` and object data. Validation refuses `imagesrcset` and no longer loads every binary asset into memory.

- Asset manifests accept case-insensitive localhost base URLs and distinguish malformed JSON from values of the wrong shape.

- Passkey forms acquire a fresh answer on each attempt, preserve the submitter and run normal form validation and submit listeners. Invalid registration arguments now raise `{invalid_option, passkey, Key, Reason}`.

- WebAuthn validates server options and stored passkey fields separately from browser answers. Catch `{invalid_option, webauthn, Key, Reason}` for configuration mistakes. User identifiers must contain 1 to 64 bytes.

- `zev_supabase_web:install_storage/1` now installs durable token stores configured through `new/1`. Replace `invalid_supabase_require_options` with `{invalid_option, supabase_web, Key, Reason}`. Browser integrations can read the canonical origin through `zev_session:origin/1`.

- Supabase distinguishes invalid request arguments from transport failures, connects to IPv6 literals over TLS and bounds sign-in credentials. Malformed provider headers return `invalid_response`.

- PostgreSQL TCP connections now require `ssl => required` and `{verify, verify_peer}` in `ssl_opts`. Unix sockets remain supported. For a non-map configuration, replace `{error, invalid_options}` with `{error, {invalid_option, postgres, options, expected_map}}`. A replica session or non-UTF-8 server returns `replica_session` or `unsupported_server_encoding`. Offline migrations can raise `statement_timeout_ms` on a dedicated connection.

- SQLite rejects filenames starting with `file:` to prevent URI parameters silently changing persistence. Use an absolute path or prefix a literal relative name with `./`.

- `zev_pool:retirements/1` reports counts of startup failures, lease timeouts and borrower or worker exits without exposing connection settings.

- The channel notifier and membership scope can recover together from up to three failures in five seconds.

- Live replaces `invalid_live_limits` with `{invalid_option, live_limits, Key, Reason}` and returns 429 for late admission refusals. Missing event content types return 415. Duplicate JSON keys return 400 and single-value field lists now yield the value directly.

- Mnesia installation errors replace `check_directory_schema_and_table` with the failing stage. Starting the store while Mnesia is stopped reports `mnesia_not_running`.

- CORS policies can expose selected response headers and set a cache lifetime in seconds for successful preflights.

- Configure URL-encoded form limits and repeatable field names through `zev_http:form/2`, the CSRF middleware or browser sessions. The defaults still reject duplicate fields.

- Set `num_acceptors` and `request_timeout_ms` on a direct Cowboy listener.
  The defaults remain 10 and 5000. Code catching `{unknown_options, Keys}`
  or listener option match failures should now match
  `{invalid_option, cowboy, Key, Reason}`. Invalid ports and IP addresses now
  fail validation before the listener tries to bind.

- Template names, static asset names and static URL prefixes now reject
  a trailing newline before reading files or registering routes.
  Printing a tuple such as a date in Mustache raises
  `{unsupported_template_value, Path}` in place of `unsupported_term`.
  Format dates before passing them to a template.

- If you match `{invalid_option, engines, Name, expected_renderer_registration}`,
  use `{invalid_option, views, engines, expected_renderer_registration}` for
  app configuration. Direct calls to `zev_view:middleware/1` raise
  `{invalid_option, view, engines, expected_renderer_registration}`.
  Both keep the supplied alias private. A renderer that returns a non-map
  from `metadata/2` raises `{invalid_renderer_metadata, Module}`.

- Static option errors use `{invalid_option, static, Key, Reason}` for
  `compress`, `max_bytes` and `prefix`. Change error matches on
  `static_prefix` to `prefix`.

- `zev_http:form/2` accepts `max_bytes` and `max_fields`. The defaults are unchanged.
  If you catch configuration errors in JSON, query, cookie or SSE helpers,
  match `{invalid_option, Scope, Key, Reason}` with scope `json_body`, `query`,
  `cookie` or `sse`. This replaces `invalid_json_body_options`,
  `invalid_query_options`, `invalid_cookie_option` and SSE option match failures.

- Duplicate route diagnostics identify the conflicting path, including
  static asset URLs. Code matching `{duplicate_route, Method}` still works.
  `zev_router:compile/1` raises `invalid_routes` for a malformed list.

## 0.14.0

Ze'ev 0.14.0 requires Erlang/OTP 28 or newer. An HTTP client and a
WebSocket subscriber can now work with the same record on one listener.
The [board walkthrough](docs/site/priv/views/docs/channels.md#tutorial)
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

- The [durable board](examples/board/README.md) recovers committed moves
  across restarts with SQLite or PostgreSQL and server-side sessions.

- An experimental WebSocket route can share a Cowboy listener with HTTP
  and reuse a signed-in browser session. Standalone clients still join
  with a token. Plain requests to the upgrade helper receive 426 with
  the WebSocket Upgrade header. See the [one-port board](experiments/one_port/README.md).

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

## 0.13.0

Ze'ev 0.13.0 requires Erlang/OTP 28 or newer. It adds optional packages for
libSQL, Firestore, SurrealDB and Redis or Valkey sessions. Existing apps can
keep their current stores.

**Upgrading from 0.12**

Before changing dependencies, review the following in your app.

- Check model names and scope rules. Undeclared models raise
  `{unknown_model, Model}`. Update startup error handling for
  `adapter_unavailable`, `driver_unavailable` and `adapter_failed`.
  A missing adapter now stops the pool from starting.
- If you catch template errors, match `{template_lambdas_not_supported, Path}`.
- Remove unknown channel and WebSocket options. Check that WebSocket
  handlers export all five callbacks and that `origins` is a list of binaries.
- A `revoked` reply means the command may have committed. Recheck access
  and read fresh state before deciding whether to retry.
- Handle `{error, busy}` when a SQLite reader blocks a commit. The write
  has rolled back and can be retried after the reader finishes.

After upgrading locally, run these checks before deploying.

- If you maintain a session store, run the shared contract tests for concurrent
  reads and saves.
- Run a local export to check for conflicting paths and invalid HTML assets.
  Replace YAML anchors, aliases and merge keys. Indent with spaces.

**What changed in 0.13.0**

- Use `zev_libsql` to [store records on a libSQL server](docs/site/priv/views/docs/adapters.md)
  with Ze'ev models, migrations, transactions and revision checks. The
  optional adapter uses Hrana 3 over HTTP without a native SQLite driver.

- **Share browser sessions across app servers.** The optional
  [zev_session_redis](docs/site/priv/views/docs/sessions.md) store uses
  one Redis or Valkey primary for expiry, version checks and atomic session
  renewal. Existing stores and the default bundle are unchanged.

- Keep JSON documents in SurrealDB with the optional `zev_surrealdb` package.
  Replacing or deleting a document checks the revision you read, so a stale
  editor can reload the latest changes before trying again.

- Save a [Firestore document](docs/site/priv/views/docs/adapters.md)
  only if nobody else has edited it. The optional `zev_firestore` client
  returns a conflict when the saved revision has changed.

- **A static export no longer reports success for a broken site.** Three
  cases used to export and validate as `ok`. A comment or inline script too
  large to scan (about 10 MB) now raises `{export_scan_limit, Source, Reason}`
  instead of leaving the links after it unchecked. Two paths that differ only
  in letter case, such as `/About` and `/about`, raise
  `{export_path_case_collision, First, Second}` on every operating system.
  Assets named `.html` or `.htm` have their local links rewritten for the
  prefix and checked like pages. Exports that used to succeed can now fail:
  rename one of two case-colliding paths, and fix broken local links in `.html`
  assets. HTML assets also fail validation for duplicate IDs, a `base`
  element or a `srcset` attribute. A self-contained `404.html` keeps its own
  `<style>` element and `style` attributes; addresses inside them are not
  rewritten or checked.

- **A static export accepts the links browsers accept.** A Google Fonts URL
  containing `|`, a `mailto:` subject with a space and similar external links
  used to abort the export with a bare `function_clause`; they now pass through
  as written. Local links containing spaces or non-ASCII characters are
  percent-encoded and still checked. A local link that cannot be read raises
  `{unsupported_export_link, Source, Link}`, and an out-of-range character
  reference such as `&#x110000;` no longer stops the export.

- **Front matter that would load as different data is rejected.** YAML anchors
  (`&name`), aliases (`*name`), merge keys (`<<`) and tab indentation loaded
  without error as values the author did not write. `zev_frontmatter:parse/1`
  now raises `{unsupported_frontmatter_yaml, Feature, SourceLine}`, and content
  preparation reports the file and line. In content that used them, repeat the
  value where you need it, indent with spaces, and quote text that starts with
  `&` or `*`. A quoted `"<<"` key still loads as an ordinary key.

- **WebSocket route mistakes fail at startup and keep request headers out of
  logs.** Wrap a route's options in the new `zev_websocket:options/1`, as in
  `{"/v1", zev_websocket, zev_websocket:options(#{handler => board_channel})}`,
  and a mistake stops the application with
  `{invalid_option, websocket, Key, Reason}`. Routes mounted without it get the
  same check on each WebSocket upgrade request and answer 500; the crash report no longer
  contains `Cookie` or `Authorization`. A route now fails if `handler` is
  missing or is not a loadable module exporting `authenticate/1`,
  `authorize/3`, `init/3`, `view/1` and `handle_request/2`, if `origins` is not
  a list of binaries, or if the options hold an unknown key. Unknown keys used
  to be ignored: remove them.

- **Logs distinguish identity-service failures from bad credentials.** The socket or channel worker logs an error when your
  `authenticate/1` or `authorize/3` raises, naming the callback and the
  exception class. An authentication exception returns `forbidden`. An
  authorization exception in the channel worker during a join returns
  `unavailable`. A failed access check on the socket closes it with code 1008.
  The log omits the token, identity, reason and stack trace.

- **Reading a session no longer fails because another tab saved it.** A
  request that only read the session was answered 409 when another request
  saved the same session before it finished. It now returns its own response.
  A write or renewal from a stale session, any request against a cleared,
  renewed or expired session, and a stream overlapped by a save still get 409;
  the [session guide](docs/site/priv/views/docs/sessions.md) lists the cases.
  The memory, Mnesia and Redis stores are updated. A custom store should
  return the current snapshot, unchanged, for a `touch` with an old version of
  a live key; the shared store contract now checks this, and until a store is
  updated its readers keep getting 409.

- **A broken channel callback says so in the log.** When `authorize/3`,
  `init/3`, `view/1` or `handle_request/2` raised or returned the wrong shape,
  the membership ended or the join answered `unavailable` with no log line.
  Channels now log one error naming the callback and the exception class, never
  the reason, arguments or state. The map `init/3` returns is checked: an
  unknown key such as `topic` for `topics`, or a wrongly shaped `topics`,
  `window` or `signal`, used to join and never update; it now fails the join
  with `unavailable` and logs the key.

- **Channel replies distinguish refusal from lost access.** Previously,
  `zev_channels:request/3`
  returned `{error, forbidden}` both when `authorize/3` refused a command and
  when the caller lost view access before the reply. The latter case is now
  `{error, revoked}`, so `forbidden` always means the command did not run. Code
  that matched `forbidden` to detect a revoked membership must also match
  `revoked`. WebSocket clients see no change.

- **An idle Live stream asks the session store for less.** Each open stream
  loaded its session four times a second plus once per component; it now loads
  once a second plus once per component, and the
  [Live guide](docs/site/priv/views/docs/live-components.md) states the cost.
  Expiry, sign-out and renewal end a stream as quickly as before. For every
  server-sent event stream, an `authorize` function is now called once, not
  twice, on a heartbeat whose snapshot the client already holds.

- **A Mustache page renders whatever else request state holds.** A function,
  or a map with integer, tuple or string keys, anywhere in `state`, `data` or
  `params` failed every page, including pages that never read it, and render
  time grew with unread state. Rendering now skips map entries whose
  keys appear nowhere in the template or its partials. Templates can name integer and string keys, as in
  `{{state.cart.1}}`. A tag that selects a function as its value raises
  `{template_lambdas_not_supported, Path}`, where `Path` is for example
  `[state, clock]`; code that matched the bare atom
  `template_lambdas_not_supported` must match the tuple.

- **A misspelled database adapter no longer leaks the password.** A wrong
  adapter name, or a driver missing from the build, put the connection
  settings into the error from `zev_store:open/3` and into a crash report on
  every pool reconnect. Opening now returns `{error, Reason}` with
  `{adapter_unavailable, Adapter}`, `{driver_unavailable, Module}` or
  `{adapter_failed, Adapter}` as the reason. These errors omit the settings. A pool whose adapter cannot be loaded now refuses to
  start and names it, instead of retrying; an adapter that raises in `open/1`
  returns an error instead of crashing the caller.

- **A misspelled model name gets one clear error.** Depending on the function,
  an undeclared model crashed with `{badkey, Model}` and every schema in the
  report, returned `invalid_query` or `invalid_change`, or raised `forbidden`.
  Every `zev_store` function now raises `{unknown_model, Model}` before
  writing anything. Calls that used to return a tuple for this mistake now
  raise: `page`, `save_all`, and any call on a scoped store for a model the
  scope has no rule for, which returned `{error, forbidden}`.
  `zev_store:scope/2` raises it for a rule naming an undeclared model.

- **A busy SQLite database says it is busy.** `plan/1`, `migrate/1` and drift
  checks on a database locked by another connection crashed the store and its
  caller, so `zev db setup` ended in a crash report; they now return
  `{error, busy}` and the command prints its "Database busy" message. A
  transaction whose commit is blocked by a reader is rolled back and returns
  `{error, busy}` with nothing saved; the store stays open, where it used to
  close for good and a pool answered `unavailable`.

- **Malformed header bytes are the client's error.** A `content-type` or
  `access-control-request-headers` value containing bytes that are not valid
  UTF-8 used to produce a logged 500. `zev_http:form/1` now returns
  `{error, 415}`, a CORS preflight gets the usual 403, and the CSRF middleware
  treats the request as not being a form. Only spaces and tabs are trimmed
  around a form media type or a requested header name.

- **Live reload survives a file it cannot read.** When a watched file could not
  be read at the moment a compile or Tailwind build finished, the development
  watcher stopped for the rest of the session without saying so. It now
  reports the problem, keeps the running app unchanged and repeats the build
  once the files can be read. The same holds while the watcher starts.

- **Tests that start your app pass under `rebar3 eunit --cover`.** They used to
  fail with `{cannot_locate_priv_directory, App}`.

- **Generators work in an app module that uses macros or `-ifdef`.** A
  `?MODULE`, `-define`, `?LOG_INFO(...)` or `-ifdef(TEST)` block anywhere in
  `src/APP.erl` stopped `zev g page`, the other route generators,
  `zev add sessions` and `zev add live` with a message blaming the route list.
  Generators now read only the functions they edit. A macro inside `routes/0`
  or `config/0`, or either function defined under conditional compilation, is
  still refused, with a message naming the macro or block and its line. No app
  that worked before is newly refused.

- **`zev registry` refuses an existing `hex` entry without a network call.**
  The refusal is immediate and is no longer reported as a network failure when
  offline.

## 0.12.0

Ze'ev 0.12.0 still requires Erlang/OTP 28 or newer. This release
changes how apps start browser sessions, create passkey forms and
manage Live and WebSocket capacity. Test these breaking changes with
a fresh browser session before deploying.

- **Browser sessions.** On a first visit, a GET or HEAD handler that needs
  a session can return the literal CSRF token in a header or in the GET
  body. If you encode the token or omit it, wrap the response in
  `zev_session:ensure(Response)`. Ordinary session writes also save the
  session. Every stream under `zev:browser()` needs a session. Use
  `ensure/1` for a new stream because streams cannot write session data.
  Serve session-free streams outside this middleware. Session middleware
  ignores unrelated cookie values. See the [sessions guide](docs/site/priv/views/docs/sessions.md).

- **Passkey forms.** Replace placeholder sign-in IDs with
  `zev_passkey:start()`. Keep `zev_passkey:start(UserId)` for registration.
  Save the ceremony with `zev_passkey:keep/2`. Reload open forms after
  deployment. Each verification attempt consumes the challenge, so show
  a fresh form after a failure. The new
  `zev_session:take/2` commits immediately in the handler, independently
  of queued response edits. See the [authentication guide](docs/site/priv/views/docs/auth.md).

- **Existing passkeys.** Registration reports backup eligibility and
  state. Existing records without those flags still work if their keys
  meet the new checks for size, RSA parameters and P-256 points. RSA
  integers with leading zero bytes and even exponents are rejected.
  Passkey inputs support up to 16 nested CBOR containers or tags.

- **Live streams.** By default, anonymous visitors can use 224 of 256
  connections on a node. To use the reserved capacity, have authentication
  middleware assign a verified integer or nonempty binary `user_id` in
  request state before Live runs. Keep checking access in each component.
  To share the entire pool, set `max_anonymous_connections` equal to
  `max_connections`.

- **Channels.** Memberships with topics share a separate limit inside the
  subscriber pool. The defaults allow 768 per node and 32 per stable
  identity on that node. See the [channels guide](docs/site/priv/views/docs/channels.md)
  to size the pool. The limit on outstanding commands per membership
  drops from 128 to eight. Allow at most 16 pending requests per
  socket, including joins. After three forbidden joins
  or 16 authentication attempts in ten seconds, another attempt closes
  the socket with code 1008.

- **Supabase sign-in.** Other accounts can sign in during password
  recovery. A recovery link allows three password attempts within its
  original lifetime. Set `max_bearer_checks` on the shared web connection
  to change the default of 32 simultaneous checks. Sign-out skips the
  authority when the session has no account handles. It clears the local
  session even if revocation fails and returns 503 if it cannot confirm
  revocation.

- **Supabase sessions.** The authority now accepts `refresh_timeout_ms`
  and `max_sessions_per_user`. The default per account is 32 sessions or
  half the global limit, whichever is smaller, with a minimum of one. At
  the limit, existing sessions stay active and new logins are refused.
  Pending account flows leave room for logins. Durable sessions keep
  serving other requests when a request expires before a write. Clean
  reads and idle cleanup skip writes.
  Startup, storage and refresh errors omit session data. If you
  rotate the storage key, drain traffic, stop the authority and install
  a fresh table. Switch the table and key together before restarting.
  Everyone must sign in again after rotation.

- **Model reads.** Queries accept up to 128 predicates, including scopes
  and comparisons reserved for pagination. Larger filters return
  `{error, invalid_query}`. Use one `in` predicate for a list of IDs.

- **Markdown.** Direct `zev_markdown:compile/2` calls now run in a worker
  with the same 1 MiB input and five-second limits as file loading. Pass
  state explicitly to custom front matter parsers, which run in that
  worker and must return at most 1 MiB of UTF-8 body text. Split long,
  link-heavy pages if they reach the limit. Invalid
  UTF-8 returns `invalid_markdown_utf8`. The compiler decodes repeated
  character references together and escapes combining angle brackets
  in text and attributes.

- **Downloads.** Registry lookups accept up to 2 MiB compressed and 8 MiB
  expanded. The CLI distinguishes oversized responses from signature
  failures. Tailwind compiler downloads stop at 256 MiB. HTTP failures
  report the status code and discard the staged file.

## 0.11.1

- **Ze'ev is open source.** Every package carries the [BSD 3-Clause
  license](LICENSE).

- **Packaged releases use a random control cookie.** Each user running a
  release gets one in `~/.erlang.cookie`, created before the first start and
  readable only by them. New apps are set up this way. In an existing app, stop
  the release, delete the `-setcookie` line from `config/vm.args`, then add
  `config/cookie.sh` and its `relx` entries from [Stable local
  identity](docs/site/priv/views/docs/releases.md#stable-local-identity) and
  rebuild. If you use the generated `Dockerfile`, replace
  `--home-dir /app --no-create-home app` with `--create-home app` and add
  `HOME=/home/app` to its `ENV` line. Run control commands as the same user,
  who needs a writable home folder.

## 0.11.0

- **Moving an app takes one command.** Ze'ev packages now install by version
  from a signed package registry, as in `{zev_live, "~> 0.11.0"}`. New apps
  use it already. In an existing app, update the installed CLI, commit your
  work, preview with `zev registry --dry-run`, then run `zev registry`. It
  updates the dependencies, launcher and lockfile together and runs your tests.
  A failed download restores the original files. `zev upgrade` in an app that
  still uses Git releases cannot install this release.

- Live keeps drafts and file selections on the correct form even when a
  field is named `id`. Large forms and lists take less work to update.
  Controllers still receive the complete `zev:updating` fragment. Its
  owner document now changes on each update.

- Update large ordered lists with [Live rows](docs/site/priv/views/docs/live-components.md#rows)
  or reuse rendered rows in an ordinary Erlang process with `zev_live_rows`.
  The matching browser client can copy unchanged spans. Older clients keep
  receiving ordinary edits. Live also reduces the cost of ordinary Unicode
  edits and keeps a focused field attached during eligible same-list moves
  in browsers without `moveBefore()`.

- Group reader notifications behind queued writes with `zev_batch:new(mailbox)`,
  or set `window => mailbox` on a channel membership. Each command keeps
  its reply. Existing timers and immediate delivery are unchanged.

- Diagnose slow updates with [`zev_metrics`](examples/metrics/README.md).
  In an ordinary OTP app or a Live board, compare reads, rendering, pending
  notifications, server writes and channel acknowledgements. Observation
  is off by default and adds no dependency, server or network endpoint.

- Share board changes between servers with `zev_relay`, track connected
  users with `zev_tracker`, or [combine them](examples/peers/README.md).
  Each optional package uses only OTP 28 and starts no background services.
  Existing local subscriptions and the default bundle are unchanged.

- Use [channels](examples/channels/README.md) for authorized requests and
  current-state broadcasts in an OTP application. Add `zev_websocket` to
  [connect app and game clients](experiments/channels/README.md) over JSON.
  Live continues to use POST and SSE.
- **Lifecycle change.** `zev_channels` now owns the shared notifier, batching
  and presence modules. Starting `zev_web` through OTP starts that dependency.
  Existing calls and the `zev_web` subscriber limit still work. A configured
  `zev_channels` limit takes precedence. Stopping `zev_web` alone leaves
  the notifier running. Restart `zev_channels` to apply a new limit.

- Group refreshes with `zev_batch`, track connected processes with
  `zev_presence`, or change topics without reconnecting with
  `zev_events:replace/2`. The first two helpers use only Erlang timers,
  messages and monitors. See the [examples](experiments/commons/README.md#choosing-the-pieces).
  **Compatibility change.** Topic lists now distinguish exact terms as
  Erlang process groups do. For example, `1` and `1.0` consume two of
  the 16 topic slots. Check lists that previously relied on these merging.
- A concurrency replay covers all
  five apps and a shared Live test client for concurrent browser sessions.

- Live tabs can reconnect in bursts with less delay for other users' events.
  The registry indexes tabs and session counts. Connection limits and the
  browser protocol stay the same.
- The experimental shared Markdown editor accepts independent insertions,
  deletions and replacements by character ID. It streams smaller insertion
  updates and shows up to 12 recent cursors in view. The preview now needs
  JavaScript. Use the matching experiment server and browser script together.
- Try [Commons](experiments/commons/README.md), three local Zev Live
  experiments with a multiplayer map, a shared SQLite board and a service
  dashboard. It includes
  repeatable concurrency tests.

## 0.10.0

- [Catch HTML mistakes at compile time](docs/site/priv/views/docs/html.md#limits).
  **Compatibility change.** Modules with invalid signed literals, invalid
  literal binary attribute names or duplicate names separated by a computed
  key can now fail to compile. The checks also cover the value of a final
  `?=` in a `maybe` without `else`. Use `?P(~"-1")` for the text `-1`.

- HTML constructors reuse finished children and rendering checks markup as
  it writes. **Compatibility change for hand-built tuples.** A parent can
  keep a child such as `{element, p, [], []}` as supplied. Call
  `zev_html:normalize/1` before inspecting canonical names or relying on
  validation of a child tuple. Errors inside it can now surface at
  `normalize/1` or `render/1`, with a path from the root. Valid views
  produce the same HTML.

- Generated apps can compile the project CLI on OTP 29. Live page generation
  still checks literal template settings without evaluating application code.

- Return `{replace, ~"/books"}` after a successful Live submission to replace
  the detail page in browser history. Browsers with `moveBefore()` can keep
  focus and open overlays when items change order. **Update the Live client
  asset alongside the server.** Existing recovery hooks still run.

- [Test a connected form](docs/site/priv/views/docs/live-components.md)
  with `zev_test_live:with_component/4`, `change/3` and `submit/3` using the
  current test client's cookies. The test goes through the app's routes and
  middleware, so it can exercise a form that requires sign-in.

- Use `zev_pool:run(Pool, #{wait => 50}, Fun)` to wait up to 50 ms for
  a borrowed connection to become free. The callback runs at most once.
  `run/2` still returns `{error, busy}` immediately at capacity.
  See [Data stores](docs/site/priv/views/docs/state.md).

- [Turn bare HTTP and HTTPS addresses into Markdown links](docs/site/priv/views/docs/markdown.md)
  with `linkify => true`. Plain prose stays unchanged by default.

- [Read multi-step handlers with `maybe`](docs/site/priv/views/docs/erlang-basics.md).
  The Supabase starter now uses it for todo requests and account confirmation.
  [Write conditions and loops in Erlang views](docs/site/priv/views/docs/html.md)
  with strict row matching, optional children and paired lists.

- [Find a member in the Erlang shell](docs/site/priv/views/docs/fieldnotes-records.md),
  trace a grouped query and compare revisions across a browser edit.
  Try a [one-time ledger migration](docs/site/priv/views/docs/database-operations.md)
  and [transfer form](docs/site/priv/views/docs/forms.md) with
  `escript experiments/ledger/run` after `rebar3 compile` in the framework checkout.

- Local release commands reuse completed checks for the same inputs. Use
  `escript scripts/release validate --force` for a fresh run. An interrupted
  check blocks publication even if the validator exits with status zero.

## 0.9.0

- Use `zev_store:scope/2` to restrict reads and writes by fixed fields
  or a declared parent. SQLite and PostgreSQL enforce the same rules for
  associations, reports, transactions and batches. Native SQL and store
  administration require an unrestricted handle. Other adapters must opt
  in. See [Records](docs/site/priv/views/docs/records.md).
- Start a form with `zev_store:new/2` to include defaults and fixed fields
  before validation. The same binding code accepts saved rows. A saved
  original must include its ID and revision.
- A competing SQLite model query now returns `{error, busy}` when the
  driver reports a lock timeout instead of crashing the connection.
- Declare form routes with `zev:post/2`. From a handler, use
  `zev:render(Ctx, Name, Data)` for a template or `zev:html(Ctx, Tree)`
  for Zev HTML. Pass a status after the context to redisplay an invalid
  form with HTTP 422. Lower-level handlers can use
  `zev_view:response(Ctx, Status, Presentation)`. Embed rendered trees in
  Mustache with `zev:fragment/1`. Only the tree helpers need `zev_html`.
- Start a small site with `zev new homepage --minimal`. Declare a GET
  route with `zev:get(Path, Template)`, pass fixed or per-request data
  as a third argument, or supply a response handler instead of a template.
  Read application JSON with `zev:json_file(App, Name)`. Set
  `error_handler => #{404 => ~"404"}` to render a missing page in the
  shared layout. Existing route tuples and handler functions still work.
  See [A small site](docs/site/priv/views/docs/small-sites.md).
- **Breaking change.** HTML elements take ordinary Erlang values. Replace
  `?Div(fun() -> ?H1(Title), ?P(Body) end)` with `?Div([?H1(Title), ?P(Body)])`.
  Pass one child directly. Return a list for siblings in helpers, branches
  and comprehension heads. The parse transform now only reports diagnostics.
  Discarded elements produce warnings, which stop builds using
  `warnings_as_errors`. Literal function children are compiler errors.
- **Breaking change.** Ordinary pages can host one or many live components.
  Replace `zev:live_page/1,2` and `zev_live:page/1,2` with
  `zev_live:components(Module, Routes)`. Put `{{{live}}}` in Mustache or
  call `zev_live:component(Ctx)` in Erlang. Load the matching client once.
  Each component has its own process, event order, permissions and recovery.
  Components share one stream. Render related controls in one component when
  they must update together. Rename `max_pages` and `max_pages_per_session` to
  `max_connections` and `max_connections_per_session`.
- Connect two live components on the same page. Expose a current value
  with `outputs/1`, declare an `inputs` map on the receiving component and
  handle changes in `handle_info/2`. A replacement reads current inputs
  before its first connected render. Ordinary forms keep their handlers.
- `bin/zev g live greeting` creates a component and test without adding a
  route. Add `--path /greeting` to generate an ordinary GET and template too.
  The route helper supplies a POST for live traffic when needed. Existing
  form submissions keep their handlers. Read-only components can omit
  `handle_event/3`. Releases use the bundled view packages. For full commit
  pins, setup adds matching view dependencies and prints the Rebar command
  to refresh an existing lock.
- Subscribe to local changes from a process with `zev_events:subscribe/1`.
  Call `zev_events:acknowledge/1` before rereading the current value.
- Check a field while typing or save in place with the optional
  `zev_enhance` script in `zev_web`. The same POST can still redirect when
  JavaScript is unavailable. Only an acknowledged write advances a marked
  revision.
- Offer a value to an ordinary text input or select from a static button or
  a live component. Use `zev_enhance:choice/2` and `data-zev-choices-for` with
  the existing forms script. Try the [six stages of the book editor](experiments/forms/README.md).
- Read the guides in a monochrome layout. Use **On this page** to jump to a
  section on a phone, or press `/` to find a guide. **Wrap** fits long lines
  on screen and **Copy** keeps the original indentation. Reading and navigation
  work without JavaScript.

## 0.8.0

Generate a book catalogue with native SQLite tables. Each saved book is a flat
Erlang map you can match with `#{id := Id, title := Title}`. Keep the returned
map for edits so the store can detect a newer revision. The same models,
queries and checkout rules work with PostgreSQL.

- **Breaking change.** Generated resources use integer IDs, revision-checked
  edits and real columns. Search matches literal, case-sensitive text. The
  **Next** link carries the search to the next page.
- `zev_store` provides validation, transactions, read snapshots and supervised
  connections. Use `zev_store:summarize/3` to name the fields in a report and
  `zev_inspect:trace/2` to count database requests. Choose `zev_sqlite` for a
  local file or `zev_postgres` for a shared database.
- With the app stopped, preview schema changes with `bin/zev db status --offline`.
  Review the plan before running `bin/zev db setup --offline`. The store can
  add fields to existing tables and refuses incompatible changes.
- The old `zev_data`, `zev_data_mnesia`, `zev_data_sqlite` and
  `zev_data_postgres` packages are removed. There is no compatibility layer
  or importer. Durable sessions still use `zev_session_mnesia` when configured.
- Content collections expose `zev_content:find/2,3` and `zev_content:list/2,3`
  directly in place of `zev_content:store/1,2`.
- **Experimental passkeys.** The optional `zev_passkey` library adds a browser
  element and manages challenges. Your app owns accounts and saved passkeys.
  The `zev_webauthn` verifier is hand-written and still awaits independent
  review. A simulated device is available for tests.
- The [Fieldnotes tutorial](https://hegyessy.github.io/zev-docs/docs/fieldnotes-records/)
  walks through saving and editing records. The public guides now keep the
  current section expanded on desktop and mobile. Installing the framework
  still requires access to its private repository.

## 0.7.0

- Learn with one cumulative Fieldnotes app: eight tested chapters connect pages,
  shared HTML, live interaction, forms, two saved resources, sessions, assets and
  packaging. Start with the installed 0.7.0 CLI and keep its generated dependency
  configuration; no framework source checkout or custom commit pins are needed.
  The short quickstart and deeper integration guides remain separate, and
  concept pages link to the relevant chapters.

- Carry a selected plain development config into generated data-app releases
  without a later build-configuration edit, while preserving separate release
  choices. Data setup adds an inactive deployment-config example; doctor reports
  configuration differences and unresolved storage settings. Setup and migrations
  remain explicit, with a separate deployment directory and stable node identity.

- Generate an About page without an application page module using
  `zev generate page about --template-only`. It creates the template, a rendered
  response test and a fixed-template GET route using the existing layout.
  Preview and manual registration remain available; ordinary page generation
  stays the default. The new option cannot be combined with `--script`.

- Test generated resources without maintaining a copied database lifecycle
  module. `zev_data_mnesia_test:with_store/2` owns an empty temporary Mnesia store,
  serializes fixture calls and restores configuration after success or failure.
  New resource tests combine it with the existing cookie/CSRF test client to
  exercise routed forms and saved records. Existing custom helpers are retained;
  manual database integration keeps its own isolation. Generated routed tests
  cover the resource contribution; application registration and authorization
  still need application-level journeys. New resources no longer create
  `test/APP_test_db.erl`; call
  `zev_data_mnesia_test:with_store(APP_db:schema(), Fun)` or keep a thin delegate.

- Export an application's public pages and selected content collections with
  `zev:export/3`, including configured static files and adjacent article assets.
  `zev add export` installs the optional `zev_static` library. Each build uses one
  prepared snapshot, rewrites HTML links for root or project hosting, and checks
  local destinations before replacing the previous output. Explicit paths and
  collection aliases keep export scope visible; no listener or application
  services start. Session-enabled configurations, asset manifests, redirects,
  response effects and streaming are unsupported and fail explicitly.

- Add a public journal to an existing app with `zev add content` and
  `zev generate blog posts --path /journal`. A short `content` declaration
  supplies its listing, Markdown articles, layouts and adjacent assets while
  preserving the home page. Changing the collection path moves generated links
  and routes together. Listings return flat article metadata with canonical
  URLs; posts can select developer-allowlisted layouts and adjacent CSS.
  Content directories beneath the application's `priv/` reload atomically and
  travel with packaged releases. The explicit renderer/store APIs remain usable
  independently.
  **Compatibility:** content dates are now validated, including drafts. Keep
  valid `YYYY-MM-DD` dates or RFC3339 timestamps with an explicit timezone and
  at most six fractional digits; invalid dates, leap seconds and unknown
  `-00:00` offsets fail preparation. Original `date` text remains available for
  display and text sorting; use the new UTC-microsecond `published_at` field for
  chronological ordering. Markdown `layout` and `styles` front-matter fields
  must now be text and a list of text respectively.
  Promoted `styles` now supply view stylesheet defaults. Outside a path-bound
  collection, use root-relative or HTTP(S) URLs; relative filenames fail view
  URL validation and are not resolved to adjacent CSS.

- Generated browser sessions follow the local listener when you run
  `zev server --port 4000`, including OS-assigned ports with `--no-shell --port 0`.
  The new `origin => development` setting uses an explicit `APP_ORIGIN` when
  supplied; otherwise only the development command may derive a loopback HTTP
  origin. Packaged startup requires an explicit origin. Existing binary-origin
  configurations retain their behavior and are not rewritten by setup commands.
  When adopting this mode, existing socket-free tests must use
  `zev_test:with_app/3`, a concrete test session configuration, or
  `sessions => false` for public routes; setup preserves application-owned tests.

- Live pages can join an existing application's layout with `zev:live_page/1,2`.
  `zev add live` and `zev generate live` plan the optional packages, browser
  sessions, client assets, and routes while preserving application settings.
  Simple live modules can omit `handle_info/2`; ordinary view handlers can use
  `zev_view:response/2` to apply the configured layout to rendered content.
  Optional package setup also preserves matching full commit pins for source
  previews; coordinated upgrades continue to require release tags.

- Generated resources share create/edit fields in one Mustache partial and keep
  their explicit routes together in the page module. Adding a second resource
  extends an inspectable database schema and preserves an unambiguous route
  group's middleware. Custom or ambiguous source retains the manual integration
  path; database setup and schema migration remain explicit operator steps.

- Models can call `zev_data:validate_attributes/2` for the scalar checks previously
  copied into each generated model. It checks submitted fields without casting
  or requiring omitted fields, leaving business rules in the model and stored
  write validation in the adapter. Model generation installs the data facade
  without selecting a storage adapter; `--manual-setup` preserves custom build
  configuration. Existing model code needs no changes. Scripts using
  `zev g model` with a shared build root or computed dependency configuration
  must now pass `--manual-setup` and supply `zev_data` themselves.

## 0.6.0

- Applications can use a separately released Zev UI package without the CLI
  treating it as a framework version mismatch. Upgrade, optional-library setup,
  resource generation and doctor leave plain Git dependencies from other
  repositories on their own versions.

- Live-page controllers can respond synchronously before and after DOM
  reconciliation with `zev:updating` and `zev:patched`. The first event exposes
  the detached next fragment; the second runs before focus and scroll are
  restored. Trusted controllers can preserve local interaction state while
  server-owned content and removal remain authoritative. Submit controls using
  native `form` attributes now share live reconnect gating.

- Query strings and URL-encoded forms preserve literal UTF-8 text such as
  `R&#D` and `&#77;`. Numeric HTML character references are no longer interpreted
  after percent decoding. Percent escapes still decode once, and `+` still
  represents a space.

- Concept pages explain one topic with focused setup and internally consistent
  examples. Views is split into Pages, Templates, Components, Layouts, HTML,
  Markdown and Content collections; State is split into Data stores, Records,
  Models and Forms. Routing, assets, page behavior, middleware, sessions, sign-in
  and live pages follow the same structure. Record examples use one schema,
  asset examples include their required files, and reload instructions
  distinguish development from packaged releases.

- Full walkthroughs have their own destinations: the live member editor at
  `/docs/live-member-editor`, private todos at `/docs/private-todos`, durable
  sessions at `/docs/durable-sessions`, and the esbuild recipe at
  `/docs/asset-build`. Update bookmarks to removed sections of the old concept
  pages. Existing tutorial files remain covered by their integration checks;
  the cumulative tutorial is still follow-up work.

- Zev UI is maintained in its own repository
  with its own releases, examples and component history. It was a source preview
  in this repository, rather than a package in the published 0.5.0 release.

**Upgrade:** OTP 28 remains the minimum. Source-preview pins and older project
CLIs with separately released Ze'ev-named packages may need a manual first
upgrade. Follow the [0.6.0 release notes](http://localhost:8080/docs/release-0-6-0#upgrade).

## 0.5.0

- Clarify internal Supabase session transitions, durability barriers, replies,
  and worker cleanup without changing public APIs, storage formats, or session
  behavior.

- Configuration failures in `zev_supabase:new/1`, `zev_supabase_web:new/1`
  (and its `from_env/1` option validation), Supabase authority setup, and live
  page callbacks now identify the setting and expected requirement with
  `{invalid_option, Scope, Key, Reason}`. Supplied values remain omitted from
  errors and ordinary formatted exceptions. The startup diagnostic explains
  these requirements in plain language. Update code catching the previous
  `{invalid_supabase_config, configuration}`, `invalid_supabase_web_options`,
  or `invalid_supabase_sessions_options` setup errors, or live callback
  `{badmatch, false}` errors. Live-page unknown option names now use the fixed
  `unknown_keys` reason instead of listing supplied keys. Valid settings and
  runtime authentication are unchanged; `zev_supabase:key_type/1` retains its existing invalid-client error.

- Serve the installed LiveView browser bundle through the normal static asset
  pipeline with `static => #{include => [fun zev_live:assets/0]}`. Resolve its
  URL with `zev_assets:url/2`; no extra route or copied JavaScript is needed.
  Included assets share the existing byte budget, compression, revalidation,
  reload, and route inventory. Existing explicit `zev_live:client/0` routes and
  standalone consumers remain supported. The opt-in is disabled with static
  serving and does not expose other dependency files.

## 0.4.0

**Compatibility with 0.3.1**

- Resource generation now installs optional libraries, runtime application
  entries, and development configuration by default. Preview with `--dry-run`.
  For custom configuration or shared builds, use `--manual-setup` and wire those
  pieces explicitly. `--manual-database` preserves an existing database module;
  database installation and schema changes remain separate offline steps.
- Automatic route insertion requires inspectable route declarations. Generated
  path helpers are supported; grouped, concatenated, or other computed routes
  require `--no-route` and manual registration.
- Existing generated files are not rewritten by an upgrade. Existing method-based
  pages and module layouts remain supported; adopting explicit actions, form
  casting, path helpers, and template layouts is optional. Pages using the new
  path helpers require stored IDs to be valid path segments other than `new`;
  validate or translate imported IDs before exposing them.
- Erlang/OTP 28 remains the minimum. Upgrade every direct Ze'ev dependency to the
  same version; updating the installed CLI alone does not update an application.

- Parse JSON request bodies with `zev_http:json_body/1,2` instead of repeating
  decoder guards in handlers. The helper accepts any JSON value with binary
  object keys, checks a configurable byte limit before decoding, and returns
  explicit 400, 413, or 415 errors. Application validation, session protection,
  and response construction remain explicit.

- Rename a generated resource's collection address in its application-owned
  paths module to update route declarations, links, forms, and redirects together.
  URL helpers encode decoded record IDs once using `zev_router`; existing generated
  applications keep their source until they choose to adopt the helpers. Route
  generation statically checks the supported helper forms for collisions and
  continues to require manual registration for custom computed routes.
  Generated HTTP pages require stored IDs to be valid path segments other than
  the reserved `new`; imports must follow the same rule as their URL helpers.

- Name a layout template directly with `views => #{layout => ~"layouts/site"}`
  or a per-page layout override. New apps use this form without a pass-through
  layout module. Existing module layouts and `false` remain supported, with the
  same content/head slots, page data, assets, and escaping behavior. Existing apps
  keep their files; adopting the template form is optional.
  The Supabase starter pins the coordinated 0.4.0 runtime, so its generated
  layout works without dependency edits.

- Show framework routing failures and unexpected request errors through an
  optional `error_handler`, using the application's normal views and layout.
  Error handlers receive a fresh context with a safe status, reason, and diagnostic
  ID. Original HTTP status and policy headers remain authoritative; deliberate
  handler responses keep their format. Failed error rendering falls back once
  to the original generic text response without repeating application work.

- Test multi-request form journeys without opening a socket using `zev_test`
  in the `zev` bundle. Carry cookies explicitly, submit a captured form's hidden
  fields, and follow redirects with a limit. An optional fixture owns a fresh
  memory session store; application workers and data setup remain explicit.
  Canonical form, resource, and JSON-session tests use the shared client.

- Cast submitted form text through a trusted field allowlist with `zev_form`.
  Generated resources and the private-record guide share conversion, field
  errors, and redisplay data while retaining original submitted values across
  validation failures and conflicts. Invalid boolean selections remain visible;
  model rules, ownership checks, and conditional writes stay explicit.

- Choose page actions directly in route declarations with
  `zev_view:page(Module, Action)`, and apply shared route middleware with
  `zev_web:group(Middleware, Routes)`. Generated resources and the private-record
  guide use explicit actions instead of dispatching again on URL patterns.
  Existing method-based pages, fixed templates, and flat route tuples remain
  supported. Automatic CLI registration now requires literal methods and paths
  in every existing route; use `--no-route` to register grouped or computed routes
  manually.

- Restore live-update subscriptions reliably after notifier failures. Topic
  membership and notification state now share an explicit supervised lifecycle,
  so worker restarts cannot collide with a still-exiting membership process.

- Generate a first resource with its session and Mnesia dependencies and development
  configuration already wired. Add optional libraries to existing apps with
  `zev add sessions`, `zev add data`, or `zev add html`; preview changes with
  `--dry-run`. Existing pins and custom settings are preserved, and unsupported
  configurations stop before any files change. Resource generation now installs
  this wiring by default; use `--manual-setup` to retain manual installation in
  custom or shared builds. Database installation and schema changes remain
  explicit offline operations.

## 0.3.1

- Generate apps and manage installed skills with the Homebrew CLI on OTP 29.
  Skill directory cleanup uses supported exception syntax, so compiler warnings
  no longer prevent the command helper from loading. OTP 28 remains supported.

## 0.3.0

- Find application guidance through a shorter shared AI skill, with focused
  page, form, HTML, and LiveView references and targeted installed API lookup.
  Skill installation, updates, and edited-file protection are unchanged.

- Read native Erlang API documentation for all 46 public framework modules
  from shell help or `code:get_doc/1`. Module overviews and public function,
  type, and callback contracts ship in the compiled libraries. Compiler checks
  keep public APIs covered as they grow; implementation modules and hooks are
  explicitly hidden from help. Runtime APIs and dependencies are unchanged.

- Reduce storage work for concurrent durable-session reads, including live-page
  validity checks. Already queued reads share a bounded transaction and log
  flush, preserving logout ordering, expiry, and crash recovery. The store API,
  configuration, and persisted format are unchanged.

- Build interactive Erlang pages with the optional `zev_live` library. Compose
  independent regions in ordinary Erlang, sharing one page process and stream.
  Unchanged state skips rendering; versioned Unicode patches reduce changed
  HTML on the wire. The first-party client preserves drafts, focus, selection,
  scroll, and stable file inputs. Forms accept repeated fields and explicit
  multipart uploads. Reconnection validates recoverable drafts without replaying
  saves; access loss clears all protected regions. Configurable limits include
  per-session admission, and trusted connected nodes can route events to an alive
  page owner. The canonical member editor and bundled Codex/Claude guidance cover
  the API; page state is not durable and capacity is not certified.
- SSE responses may opt into a static `unauthorized` terminal event. Existing
  streams retain their close behavior. `zev_session:guard/1` exposes the existing
  load-only session validity check for long-lived application work. SSE frame
  and work budgets, the HTTP listener's `idle_timeout_ms`, and the notification
  service's `max_subscribers` are configurable.

- Start new apps with shared Ze'ev coding guidance for Codex and Claude Code.
  Choose `--skills codex|claude|both|none` (default: both), or manage existing
  projects with `zev skills install`, `update`, and `remove`. Guidance comes from
  the project's pinned CLI; updates preserve custom files and refuse edited
  managed files. Existing apps receive skills only when explicitly installed.

- Write dates and contact details with `?Time` and `?Address` in HTML components.
  Both accept content alone or attributes and content, including element blocks.

- Diagnose AMD64 Linux checks on Apple Silicon with an explicit experimental
  JIT option in the contributor runner. Document translation limits and native
  AMD64 verification requirements; generated production VM defaults are unchanged.

- Compose conditional CSS classes and attributes with `zev_html:classes/1` and
  `zev_html:attrs/1`. Conditional attribute triples control presence, while ARIA
  booleans retain explicit `"true"`/`"false"` values.

- Author HTML pages and reusable components in Erlang with the optional
  `zev_html` library. Element blocks collect siblings through conditionals,
  comprehensions, `begin`, and `try`; explicit fragments group content without
  an HTML wrapper. An inspectable tree and checked serializer provide escaping
  and HTML diagnostics, and compose with existing Mustache pages and layouts.
  Installation is opt-in; existing applications keep their rendering defaults.

- Keep local-account users signed in across ordinary app and packaged-release
  restarts with an opt-in, tested Mnesia session store walkthrough. Memory
  sessions remain the default; the guide covers explicit installation and
  persistent release storage.

- Use the documentation site to read guides and follow tested steps in your own
  app. The site's fixed member directory, renderer page, and greeting endpoint
  are removed; `/health` and all guide URLs remain available.

- Read and maintain the documentation as Markdown guides with tested code examples.
  The repository now keeps one small verification app; guide checks generate
  disposable apps, and release verification no longer needs a second example PR.
  Live `/docs/*` links remain the same. READMEs generated before this change
  may link to former `.mustache` source files on GitHub; use the corresponding
  `.md` source or live guide URL.

## 0.2.0

- Create an app with Supabase accounts, private records and Tailwind styling in
  one command: `zev new myapp --supabase --tailwind`. The combination also supports
  application-owned sign-in with `--local-auth`, and keeps build dependencies aligned.
  New Tailwind apps give plain form controls visible borders and underline links;
  utility classes can override these defaults.

- Follow one generated-app Supabase walkthrough without editing dependency pins.
  Existing-app integration and contributor preview instructions have separate
  guides; release preparation keeps the guide’s availability and CLI recipe aligned.

- Set up a generated Supabase app with a reviewable, repeatable database command,
  register through email confirmation, and recover a forgotten password without
  writing token or email-flow plumbing. Confirmation and recovery links stay
  bound to the requesting browser; recovery never grants private-page access.
- Keep confirmed sign-ins across restarts with optional durable browser sessions
  and encrypted Supabase credentials. An explicit local setup command creates
  the selected stores and private key file. Memory remains the default; one
  stable application node and persistent storage are required. Local-account
  apps can also retain sign-ins without using Supabase Auth.

- Build Supabase-backed applications with reusable sign-in, protected-route and
  sign-out helpers instead of copying authentication modules. Browser sessions
  and bearer-token APIs receive verified identity and scoped data access without
  exposing provider tokens in ordinary context diagnostics. The fresh-app recipe
  and guide use the optional `zev_supabase_web` integration for both Supabase Auth
  and application-owned sign-in; the low-level client remains independently usable.

## 0.1.0

- Start checkout applications, including the documentation site, on OTP 29
  without deprecated cleanup syntax stopping the CLI build.

- Start the documentation site through older installed `zev` CLIs without
  treating its launcher as invalid Erlang source.

- Start a fresh private-todo application with `zev new NAME --supabase`, or
  select application-owned accounts with `--local-auth`. The scaffold includes
  sign-in, ownership checks, forms, tests, placeholder configuration, a SQL
  migration and a complete setup/release guide, removing manual module copying.
  Preview with `--dry-run`; database setup and provider accounts remain operator
  steps. Generated apps pin the matching release libraries. Existing applications are not converted; the Tailwind
  combination is currently unsupported.

- Build private todos from an ordinary generated app using a Supabase project
  URL and API key, with confirmed email/password sign-in or an explicit local
  account alternative, ownership checks, competing-edit protection and a
  packaged release using the same remote records. Add the optional standalone
  `zev_supabase` HTTP/Auth library and server token handles. Applications adopt this guide and
  library explicitly. Existing apps, generator defaults and databases are unchanged.

- Walk developers from a generated app to Alice and Bob's private todos saved
  in PostgreSQL, with separate runtime and migration roles, isolated application
  tests, an additive SQL migration, and a relocated packaged release. This
  example retains local sign-in; Supabase Auth is covered in its own guide. Existing apps and databases are not migrated.

- Add an optional `zev_data_postgres` adapter with application-owned typed SQL
  tables and migrations, bounded supervised connections, conditional writes,
  and collection queries. Preserve binary IDs and omitted/null field states.
  Text excludes NUL and integers use signed 64-bit values; search and cursor
  pagination remain unsupported. Existing apps select and configure this
  package explicitly; generated apps and existing databases are unchanged.

- Replace the private-todo guide's fake login with application-owned local
  accounts and password verification. Walk through operator-created Alice and
  Bob accounts, private record ownership, persistent accounts and todos,
  restart sign-out, and a fresh packaged release. Existing apps must adopt the
  example explicitly; this does not migrate existing databases or add a shared
  authentication library.

- Generate an application-owned Dockerfile and Docker ignore list for Linux OTP
  28 release builds and a non-root runtime. Generated apps explicitly read
  `BIND_IP`, defaulting to loopback locally and all container interfaces in the
  image; `PORT` retains its existing behavior. Existing apps must add or adapt
  the files and configuration themselves. Document SSH-agent build access,
  runtime configuration, persistent data, and local container verification.
  Newly generated releases exclude Erlang source files.

- Add `zev upgrade [VERSION] [--dry-run]` to update all direct tagged Ze'ev
  dependencies together, including literal pins in `rebar.config.script`.
  Preserve comments and unrelated declarations, resolve dependencies, and run
  app tests. Restore original files on dependency failures; retain failed-test
  upgrades with explicit recovery commands. Apps using plain release versions
  stay on plain releases by default. Older project CLIs need one manual upgrade
  before this command is available.
- Add `zev doctor` for CLI provenance, declared/locked/available library versions,
  OTP, rebar3, optional Tailwind/Deno tools, and configured Git access. The
  installed command handles diagnostics inside broken or cold projects without
  fetching dependencies, compiling app code, or starting the app. Required
  failures return nonzero. Trusted project configuration scripts still execute;
  loaded-version reports describe the diagnostic VM, not a running server.

- Report startup and configuration failures as readable diagnostics naming the
  affected file, route, callback, renderer, or setting, the rejected rule, and
  a concrete fix. Startup, resource loading, and route inventory use the same
  formatter while preserving existing structured Erlang exception terms for
  tests and programmatic handling, with
  `zev_errors:format/1` available for caught exceptions.

- Add checked asset URLs through `{{#asset}}name{{/asset}}` and
  `zev_assets:url/2`, page-specific module scripts/styles, and `zev g page --script`.
  Existing layouts opt in by adding the rendered `head` slot once; generated
  layouts include it. Unknown asset names fail during rendering.
- Add the optional OTP-only `zev_asset_manifest` package and bundle setting for
  validated fingerprinted builds. Include an esbuild recipe and persistent
  publication, rollback, and explicit retention example. With a manifest enabled,
  asset helpers resolve declared aliases only; plain asset URLs remain available.

- Add `zev server --no-shell` for scripts, editor tasks, and background jobs.
  Logs go to stdout, Ctrl-C and SIGTERM stop the app cleanly, startup failures
  return a nonzero status, and development reload remains available. The shell
  remains the default for `zev server` and `zev console`. With `--no-shell`, `--port 0` selects a
  free port and the startup log prints its address. New project launchers now
  pair `bin/zev` with `bin/zev.escript`; commit both files. Existing projects
  can use the updated installed CLI after upgrading their pinned dependencies.
  Apps generated by this version require an updated installed CLI, or direct
  use of `bin/zev`; older installed CLIs cannot interpret the new shell wrapper.

- Run repository tests and release verification locally during early development.
  Remove hosted CI and automatic publication on merge. Release preparation,
  publication, and installation follow-ups use local commands; publication tests
  the merged commit before creating its immutable tag.

- Serve files in the app's `priv/public/` at fixed root URLs, with the existing
  ETags, conditional responses, HEAD support, bounded gzip and reload lifecycle.
  `static.public_directory` changes or disables this folder; `static => false`
  disables both locations, which share the existing asset-body budget. Asset
  discovery permits the top-level `.well-known/` directory while excluding other
  hidden entries and symlinks. Duplicate routes still prevent startup. Serve the
  conventional `apple-app-site-association` URLs as JSON. Static export accepts
  `/.well-known/` asset paths and retains the deployment-prefix behavior.

- Enable Tailwind Preflight (the browser reset) in newly generated
  `zev new --tailwind` apps and reduce their default `site.css`. Existing-app
  `zev add tailwind` asks in a terminal, defaulting to No; `--preflight` and
  `--no-preflight` select without prompting. Noninteractive runs keep the
  previous no-reset default. `--dry-run` previews the selected setup. Existing
  generated applications are unchanged until their owners edit their CSS.

- Serve `.webmanifest`, `.xml`, `.map`, `.pdf`, `.mp4`, `.webm`, `.mp3`,
  and `.wasm` static files with their appropriate Content-Type. Web manifests,
  XML files, and source maps are also eligible for gzip within the existing
  size, savings, and memory limits.

- Require Erlang/OTP 28 or newer for every Ze'ev package, including independent
  library and CLI consumers. Each standalone package now declares the minimum
  in `rebar.config`. Upgrade Erlang before adopting this release if you use an
  older runtime; existing release tags retain their original requirements.
  Use sigils for escape-heavy regexes and markup, and triple-quoted literals
  for embedded documents and CLI generator helpers, preserving their values
  and generated output.

- Reorganize the documentation site around the reader's path: Start here,
  Concepts, Deployment, Integrations, and Reference. Related guides are merged
  into single pages (Views, State, Sessions, Routing, Database operations, How
  the parts fit together), and new Installation, Libraries, and Glossary pages
  are added. Guides are rewritten to be shorter, and the command line reference
  lists each command with its options.

- Adopt plain development versions with compatible patch releases and minor
  increments for features or breaking changes before `1.0.0`. Add a versions
  and compatibility guide. Release preparation can choose the next version from
  reviewed PR labels, promote the alpha series to `0.1.0`, and preserve the
  existing release PR review, validation, and publication gates.

- Serve and export static files whose names contain `@`, such as
  `apple-touch-icon@2x.png`. A static file with an unsupported character still
  stops startup, but the crash report now names the file and the character and
  lists the allowed characters.

- Inside an app, `zev --version` still prints the app's pinned CLI version, and
  now adds a line on standard error naming the installed CLI that `zev new`
  uses. Unknown or unsupported command-line options are now named in the
  error, for example `Unknown option or missing value: --tailwind`.

## 0.1.0-alpha.9

- Extend generated resources with opt-in text search, display fields, and
  revision-protected browser deletion. Generate boolean selects, first-resource
  database maintenance wiring, and an isolated Mnesia test helper. Add a
  task-oriented private-resource guide covering login, logout, ownership,
  authorization, testing, and deployment, and clarify project-local CLI
  bootstrap side effects for dry runs.

- Keep private inputs for manual asset processors outside the development
  watcher's restart path. Only published files refresh the app; saving an input
  or a failed CSS build preserves the running app and browser reload connection.
  Tailwind continues to watch its inputs when configured.

- Run the asset, Tailwind, Markdown, content, user-guide, durable-session,
  live-directory, reload, documentation, and stream lifecycle tests with Deno from
  `tools/browser`, whose `deno.lock` pins Playwright 1.63.0 and `@std/assert`.
  Install them with `deno install --frozen` and `deno task browsers` in that
  directory. The Erlang harness passes inputs as environment variables and
  explicit permissions, an unknown or empty browser selection fails instead of
  running no tests, and a standard-input lifeline lets Playwright close its
  browsers if the harness goes away. Release checks also type-check, lint, and
  format-check the tests, run the non-browser tests, and run a browser smoke
  check with retained logs on tooling changes. The Tailwind check counts
  compiler runs from plain text, so coloured CI output no longer hides them.
  Reload browser checks now use `ZEV_TEST_BROWSERS` instead of a script path in
  `ZEV_BROWSER_CHECK`. Manual sessions/HTTPS suites and the asset-fingerprint
  investigation also run with Deno: the suites share a captured Erlang fixture,
  HTTPS retains its exact-wire proxy through Deno's Node compatibility layer,
  and the fingerprint prototype uses `Deno.serve`, Web Crypto, and pinned esbuild
  0.28.2. The CSS recipe browser check also uses Deno; release CI installs no
  Node/npm tooling or separate Playwright module. All maintained browser and
  asset checks run without a separate Node.js installation.

- Add an adapters overview to the documentation site. It explains how Ze'ev
  uses adapter modules for rendering, sessions, and records; how an app chooses
  or swaps one; what a swap still requires; and where to start writing your own.

- Replace the release coordinator and recovery tests with
  `escript scripts/release` and `escript scripts/test_release_automation`.
  Preserve reviewed-head validation, immutable tags, interrupted publication,
  and tested Homebrew and standalone-example retries. Release workflows install
  Erlang tooling before coordination; no maintained tooling requires Python.

- Replace the asset-serving, optional CSS processing, and Tailwind Python
  drivers with `escript scripts/test_assets`, `escript scripts/test_asset_processing`,
  and `escript scripts/test_tailwind`. Preserve browser refresh, compressed wire
  bytes and cache validators, canonical CSS builds and failure retention,
  Tailwind source scanning, coherent code/CSS recovery and clean relocated
  releases. Full distribution integration now needs neither Python nor Node.js.
  Browser assertions and the CSS recipe use Deno.

- Replace the reload and SSE Python drivers and local live-directory helper
  with `escript scripts/test_reload`, `escript scripts/test_sse`, and
  `escript scripts/live_directory`. Preserve real CLI reloads, failure isolation
  and recovery, opt-out modes, live cards, offline recovery and revision conflicts,
  and browser protection of dirty forms and POST pages across runtime restarts.
  Erlang owns shells and browser processes; browser restart requests are atomic.
  Local prototype preparation uses only OTP and preserves example release pins.

- Replace the generated-app user-guide, Markdown, and content Python drivers
  with `escript scripts/test_user_guides`, `escript scripts/test_markdown`, and
  `escript scripts/test_content`. Preserve displayed configuration and setup
  expressions, session/CSRF forms and records, browser reload and safe rendering,
  bundle images and bodyless HEAD responses, and relocated releases with hidden
  sources. Erlang prepares canonical snippets and owns application processes;
  Playwright assertions use Deno.

- Replace the durable-session Python demo helper and test driver with
  `escript scripts/durable_sessions` and `escript scripts/test_durable_sessions`.
  Preserve the canonical standalone application, both hostname cookie jars,
  validation and CSRF checks, saved names and revocation across shutdowns and
  crashes, and offline expiry and store lifecycle checks. The local demo helper
  uses OTP-only process launching; browser assertions remain in Playwright,
  with Erlang owning the application VMs and each crash/restart.

- Replace the data, database-maintenance, and schema-recovery Python drivers with
  `escript scripts/test_data`, `escript scripts/test_database_maintenance`, and
  `escript scripts/test_database_schema`. Preserve real form edits, cursor and
  write persistence across restarts/crashes, offline generated-app and release
  commands, backups and identity/overwrite refusals, and interrupted schema
  change recovery. Executable schema fixtures remain checked against canonical
  guide snippets. Private helpers parse pagination links and submit URL-encoded
  forms, and synchronize direct-response cookies before the next request;
  consumers gain no dependencies.

- Replace the five embedded Python preparation blocks in `scripts/test_docs.sh`
  with Erlang functions in the private tooling project. Continue executing the
  displayed shell commands and canonical worker, asset, component, form, and
  minimal-app snippets. Validate SVG with OTP's XML parser and reject missing
  or ambiguous edit anchors. No Python is needed for this shell tutorial check.

- Replace the generator and path-helper drivers with
  `escript scripts/test_generators` and `escript scripts/test_path_helpers`.
  Preserve separately packaged CLI generation, emitted setup guides and tests,
  model contracts, typed/escaped/CSRF-protected forms and competing saves, OTP-only
  router checks, and standalone example HTTP links and redirects. Shared private
  helpers read actual form fields and execute setup expressions in real shells;
  framework consumers retain their dependencies.

- Replace the standalone directory driver with `escript scripts/test_directory`
  and retire its Python release-control helper. Preserve real form submissions,
  template/code reloads, graceful restarts, abrupt VM crashes, and packaged
  release persistence with launcher identity and stop checks. Private integration
  tooling uses pinned HTMerl to read form fields; framework consumers gain no
  dependencies. Release scenarios clear inherited node/config overrides before
  adding their intentional settings.

- Replace the optional-install and database onboarding drivers with
  `escript scripts/test_optional_install`, preserving the exact displayed
  dependency and database snippets, dependency closures, shared Git pins,
  unchanged lockfiles, and `--github` and `--command PATH`. Release checks still
  build an actual OTP release and drive its launcher's `rpc`, `eval`, and `stop`
  commands, verifying node name and OS process ID before writes or stops. They
  now read the displayed release configuration snippets, and editing a generated
  file fails when its expected anchor is missing. Integration helpers supply
  `SHELL=/bin/sh` to erlexec's port program when `SHELL` is unset or empty, so
  these checks also run in noninteractive environments.

- Replace standalone distribution checks with
  `escript scripts/test_distribution`, preserving package closures, shared Git
  pins, fresh-clone lockfiles, generated consumers, and coordinated upgrades.
  `--packages` and `--github` remain available. All modes use Erlang/OTP and
  external build tools; browser assertions retain their current runtime.

- Replace installed-CLI checks with `escript scripts/test_installed_cli`,
  preserving generated consumers, route inventories, project delegation, and
  `--command PATH` for Homebrew validation. Local Git fixtures and URL rewriting
  now use Erlang.

- Replace the docs CLI driver and generated fake Python executable with
  `escript scripts/test_docs_cli` and an Erlang fixture. Private tooling gains
  process, HTTP, and disposable-file helpers with ownership and group cleanup;
  pinned `erlexec` needs `make` and a C++17 compiler. Use `--unit` for helper
  tests; Common Test scenario logs live under `tools/integration/_build/test/logs/`.
  Framework consumers gain no dependencies.

- Replace release pin checks and updates with `escript scripts/release_metadata`
  and EUnit tests in the private tooling project. It requires OTP 28+ and
  rebar3, preserves dry-run checks and historical exclusions, and adds
  `--root DIRECTORY` and `--json` for callers.

- Remove the one-off asset benchmark driver and fixture.

- Add optional, independently usable `zev_static` for exporting explicit pages
  and assets through an ordinary rendering function. It depends only on the
  router and OTP. Export the documentation catalog with
  `escript docs/site/bin/static export`. Support root and project-prefix GitHub Pages
  sites, nested directory indexes, generated-link checks, and a publishing
  walkthrough. Static example links lead to local setup instructions; the local
  documentation application keeps its read-only teaching handlers.

- Replace the contributor documentation checker with
  `escript scripts/check_docs`, using OTP and the pinned HTMerl parser in a
  private tooling project. It requires OTP 28+ and rebar3; framework consumers
  gain no dependencies. Use `--test` for checker tests or `--root DIRECTORY`
  to validate another checkout.

- Add `zev_router:path/2,3` for encoded links and redirects from shared route
  patterns, and `zev_router:prefix/2` for literal hosting prefixes in declarations.
  Accept decoded binary parameter values, enforce the existing path limits, and
  report invalid values or missing/extra keys. Replace the application-owned
  prototype with these OTP-only helpers; demonstrate shared profile addresses and
  page/asset prefixes for the GitHub Pages documentation-export scenario. Helpers
  construct paths; applications still reserve IDs such as `new` where a literal
  route would win. Static export and named-route verification remain separate.

- Add `zev routes` to list explicit methods and paths, including configured
  static files, without starting application workers or a listener. Add
  `zev:routes/1,2`, `zev_web:routes/1` for declarations, and
  `zev_router:routes/1` for compiled routers. Inventories sort by path then method
  and preserve declared parameter names; inferred HEAD/OPTIONS support is
  explained separately. Document the existing routing and decoding contract.

- Standardize configuration, view, content-loader, and request-log option errors
  as `{invalid_option, Scope, Key, Reason}` without supplied values. Unknown keys
  now use `{invalid_option, Scope, options, {unknown_keys, SortedKeys}}` for all
  `zev_options:allowed/3` consumers, including CORS, sessions, CSRF, and SSE.
  This replaces previous `invalid_config`, `unknown_options`,
  `unknown_view_options`, `unknown_content_options`, `invalid_content_prefix`,
  `invalid_content_asset_limit`, `invalid_layout`, and request-log error forms;
  update callers that catch those tuples. Reject malformed renderer registrations
  with the same convention and retain sanitized diagnostic hints. Add
  `zev_cowboy:addr/1` for actual listener bindings and executable configuration
  examples for restoring defaults and replacing renderer aliases.

- Add optional standalone Tailwind CSS setup with `zev new --tailwind` and
  `zev add tailwind`, pinned/checksummed tools, Git-ignored generated CSS, and
  build/release hooks. Development reload publishes templates and CSS together
  after successful compilation. Migrate the documentation layout to Tailwind
  and add an Integrations documentation section with Tailwind as its first page.

- Document an optional Deno/esbuild CSS recipe with atomic output replacement,
  development reload, and a production build hook that fails before packaging
  incomplete assets. The app owns `deno.json`, pinned esbuild 0.28.2, and the
  `deno.lock` created by its first `deno task assets`. Production runs
  `deno task --frozen assets`; failed downloads, lock drift, compiler errors or
  warnings, and empty output preserve the previous CSS and packaged release.
  Plain applications still need no JavaScript toolchain.

- Revalidate static files with content-derived ETags and prepare beneficial gzip
  copies at load time, with correct encoding negotiation and conditional GET/HEAD.
  Originals reserve the existing asset-body budget first; optional gzip uses only
  spare capacity. Set `static.compress` to `false` to disable compression. Add MIME
  types for `.mjs`, `.woff`, `.ttf`, `.otf`, and `.avif`. This changes default asset
  response headers and adds 304/412/400/406 handling for conditional/encoding requests.

- Automate coordinated releases through a reviewed release PR, published-tag
  installation checks, and tested Homebrew and standalone-example updates.
  Interrupted releases can resume without moving tags or duplicating PRs.

## 0.1.0-alpha.8

- Apply the configured CORS policy to Ze'ev's early body-limit and body-read
  timeout responses, so allowed browser origins can read those errors. The
  bundle's optional `cors` setting shares the policy with ordinary responses.

- Add `zev_view:fragment(Ctx, Name, Inputs, Options)` for explicit component
  inputs. Inputs replace parent data and clear the inherited layout content
  slot while preserving shared context and recursion tracking. Existing fragment
  calls keep their behavior; composition still applies one outer layout.

- Move the documentation website to `docs/site` as `zev_docs` and group existing
  runnable examples under `examples/`. Add documentation and example maps,
  separate contributor instructions and records, and preserve old guide links.
  The checkout CLI and reload watcher now support the selected application folder
  outside `apps/APP`; use `docs/site/bin/zev` with this layout.

- Serve fixed templates without page modules and configurable slug routes through
  optional `zev_content` collections. Published templates and a read-only
  `zev_data` store share one prepared snapshot, including safe reload and deletion. Article bundles keep adjacent raster images
  with their document, share publication status, and use canonical slash URLs.
  Collection renderers load only their explicitly configured source folder.
  Add a generated-app publishing guide with Markdown and Mustache routes.

- Add optional `zev_frontmatter` for YAML metadata with a replaceable decoder.
  Markdown opts in explicitly, validates publishing fields, and gives front-matter
  titles precedence over headings. Ordinary Markdown keeps its independent
  dependency closure and static rendering behavior.

- Add optional static Markdown views, load-time titles, stable heading IDs, and
  a real Markdown documentation page. The adapter pins MÖRK 1.12.3, normalizes
  its uppercase HTML entity aliases, escapes raw HTML unless explicitly trusted,
  and rejects unsupported Markdown URL schemes. Parser integration uses public
  APIs; a standalone example proves developer-owned engines compose without
  the framework bundle or its Markdown adapter. Framework checkout and Markdown
  builds now require OTP 28+.

- Insert tagged rendered fragments through ordinary Mustache variables. All
  variable syntaxes now escape plain values, including triple braces and
  ampersands. Function-valued bindings (lambdas) are rejected. This intentionally
  changes the previous raw-string behavior. Bound engine-dispatch recursion
  without changing the single outer layout or native partial semantics.

- Prepare optional render-engine resources at startup and on view reload. Failed
  preparation retains the last complete resource snapshot; explicitly loaded
  Mustache registrations remain fixed.

See the [alpha.8 release notes](http://localhost:8080/docs/release-alpha-8) for
OTP requirements, rendering compatibility changes, and coordinated upgrades.

## 0.1.0-alpha.7

- Keep sessions across restarts with the optional single-node
  `zev_session_mnesia` adapter. Persist expiry, renewal, and revocation; memory
  remains the default. A focused name / Forget me demo exercises the lifecycle.
- Add experimental SSE responses for current-state updates. Development reload
  uses SSE by default, reconnects after runtime restarts, preserves dirty-form
  protection, and retains a polling fallback. Deployment/load and private-record
  authorization validation remain separate work.
- Generate routes, templates, models, and resource forms with `zev generate`,
  including validation, revision checks, tests, and explicit setup instructions.
- Add `zev db` setup, seed, backup, restore, and schema-maintenance workflows with
  explicit development and packaged-release targets.
- Consolidate user guides in the documentation site, verify browser sessions
  through a local HTTPS proxy, and simplify shared framework and test code.

See the [alpha.7 release notes](docs/releases/v0.1.0-alpha.7.md) for Homebrew and
existing-app upgrades, optional setup, and experimental feature limits.

## 0.1.0-alpha.6

- Generate explicit release VM settings with a stable `app@localhost` identity
  and loopback Erlang control listener. Ordinary release RPC and shutdown no
  longer depend on the computer's short hostname. The standalone directory
  uses the same setup, with restart and data-persistence checks.
- Intentionally drop compatibility with hostname-based release database
  identities for this early-alpha change. Select a fresh release database and
  run explicit setup; existing stores are not migrated automatically.

See the [alpha.6 release notes](docs/releases/v0.1.0-alpha.6.md) for installation
and existing-app configuration steps.

## 0.1.0-alpha.5

- Replace duplicate query/form parsing with shared strict decoding; reject
  duplicate GET route declarations in every supported literal form.
- Preserve live resources across registry restarts and development reloads,
  normalize binary watcher paths, retain route information through CORS errors,
  and prepare browser middleware once per configuration.
- Add collection-wide text search combined with exact filters before pagination.
  Older adapters explicitly reject search unless they opt in.
- Move the standalone directory onto public data and browser libraries, with
  team filters and 12-member pages. New members use generated IDs, and the example
  uses a separate database folder without importing old data.
- Add coordinated release preparation, stronger shared adapter contracts, and
  focused reference guides with existing README anchors preserved.

- Add `zev_data:page/3` with exclusive Next/Previous cursor navigation. Existing
  `query/3` calls and third-party adapters keep their original contracts.
- Enable Mnesia pagination through an explicit scope and secret key, with
  authenticated encrypted cursors and shared adapter contract tests.
- Add a paginated member directory to the data walkthrough. Pages read the live
  collection; snapshot traversal and combined ranges remain unsupported.

See the [alpha.5 release notes](docs/releases/v0.1.0-alpha.5.md) for upgrade steps
and the intentional changes to the standalone example.

## 0.1.0-alpha.4

- Add optional sessions, CSRF, CORS, environment settings, and data/Mnesia packages.
- Add a member-profile walkthrough and per-application installation guides.

See the [alpha.4 release notes](docs/releases/v0.1.0-alpha.4.md).

## 0.1.0-alpha.3

- Generated apps no longer need a routing marker comment. Page generation finds
  the list returned by `routes/0`, preserving surrounding code and comments.
- Empty route lists and compact formatting are supported. Computed route lists
  still use `--no-route` for manual registration.

Existing marker comments can stay. To remove one and continue generating pages,
first update your app's three Ze'ev tags to `v0.1.0-alpha.3`, then run
`rebar3 upgrade zev,zev_cli,zev_dev` and `bin/zev test`. Restart the development
server afterwards. Updating Homebrew alone changes the CLI for new apps.

## 0.1.0-alpha.2

- Install the standalone `zev` command with the private `hegyessy/tap` Homebrew package.
- Create apps without keeping a framework checkout. Inside an app, the installed
  command delegates to the project's own `bin/zev`, preserving its chosen CLI version.
- Homebrew supplies Erlang and rebar3. GitHub SSH access to both private repositories
  is still required.
- Installation guides now start with Homebrew and use `zev new`, `cd`, and `zev server`.

Existing apps can keep using their current `bin/zev`; no launcher replacement is
required. To upgrade an app, change the three Ze'ev tags in `rebar.config` to
`v0.1.0-alpha.2`, then run `rebar3 upgrade zev,zev_cli,zev_dev` and `bin/zev test`.
Restart the development server afterwards.

## 0.1.0-alpha.1

First private release of the independently installable Git subdirectory packages,
including project/page generation, development reload, and the documentation app.
