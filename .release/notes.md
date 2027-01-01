# Ze'ev 0.13.0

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

- Use `zev_libsql` to [store records on a libSQL server](https://hegyessy.github.io/zev-docs/docs/adapters/)
  with Ze'ev models, migrations, transactions and revision checks. The
  optional adapter uses Hrana 3 over HTTP without a native SQLite driver.

- **Share browser sessions across app servers.** The optional
  [zev_session_redis](https://hegyessy.github.io/zev-docs/docs/sessions/) store uses
  one Redis or Valkey primary for expiry, version checks and atomic session
  renewal. Existing stores and the default bundle are unchanged.

- Keep JSON documents in SurrealDB with the optional `zev_surrealdb` package.
  Replacing or deleting a document checks the revision you read, so a stale
  editor can reload the latest changes before trying again.

- Save a [Firestore document](https://hegyessy.github.io/zev-docs/docs/adapters/)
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
  the [session guide](https://hegyessy.github.io/zev-docs/docs/sessions/) lists the cases.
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
  [Live guide](https://hegyessy.github.io/zev-docs/docs/live-components/) states the cost.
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

## Upgrade

From the app directory, run `bin/zev upgrade 0.13.0 --dry-run`, then `bin/zev upgrade 0.13.0`. The command updates every direct Ze’ev package, refreshes the lockfile and runs the app's tests. Review and commit `rebar.config`, `rebar.config.script` when present, and `rebar.lock`. Updating Homebrew only upgrades the global CLI.

Apply any configuration or data steps described above, then restart development servers and rebuild packaged releases. See the [upgrade guide](https://github.com/hegyessy/zev/blob/v0.13.0/README.md#upgrade-an-app).
