# Ze'ev 0.15.0

Ze'ev 0.15.0 requires Erlang/OTP 28 or newer. You can set limits for individual
forms, accept repeated fields by name and page through content by tag.
This release also changes database connection requirements and catches
more configuration errors at startup.

**Before upgrading from 0.14.0**

- For PostgreSQL over TCP, configure `ssl => required` and include
  `{verify, verify_peer}` in `ssl_opts`. Supply the trusted CA and the
  server name that matches the certificate. See the [PostgreSQL example](https://hegyessy.github.io/zev-docs/docs/postgresql/).
  Unix socket connections still work.
- For SQLite, replace any `file:` URI with the actual database path.
  Check the path against your existing database before starting the app.
  Use `./file:report.db` only for a file literally named `file:report.db`.
- Check that configured Mustache layouts and error templates exist. Use
  binary paths with `zev:get/2` and `zev:get/3`. Format dates before rendering them.
- Move Ze'ev dependencies from rebar3 profiles to the top-level `deps`
  list. Keep a copy of the original configuration and lockfile.
- If you use a custom Live client, send a content type with each event,
  remove duplicate JSON keys and check handlers that expect a list for
  a single form value. Review the error patterns below before running
  your tests.

**Changes in 0.15.0**

- Route helpers now include `put/2`, `patch/2` and `delete/2`. Static MIME
  matching ignores extension case and includes HTM and CSV. Resource
  restarts return 503 while no snapshot is available.

- Configuration errors identify the option under `static`, `views.engines`
  or `content.alias` without exposing supplied aliases. Diagnostics link
  to the published guides and explain optional packages, content and export errors.

- The CLI skips retired versions across direct registry dependencies,
  leaves unrelated `zev_` packages alone and flags framework pins in
  profiles before rewriting files. Launcher compilation reports warnings
  without halting.

- Tailwind rejects unknown configuration keys and consistently returns flat error messages.

- Content listings support offsets and tag membership and reject unknown fields. Collections validate renderer metadata, reserve URL fields for bound routes and reject whitespace in slugs. Adjacent assets now support ETag revalidation.

- Markdown option errors in `compile/2` and `prepare/2` now use `{invalid_option, markdown, Key, Reason}` for unknown settings, invalid flags and invalid front matter decoders.

- Static exports rewrite and check `formaction`, `cite`, `xlink:href` and object data. Validation refuses `imagesrcset` and no longer loads every binary asset into memory.

- Asset manifests accept base URLs that spell `localhost` in any letter case and distinguish malformed JSON from values of the wrong shape.

- Passkey forms acquire a fresh answer on each attempt, preserve the submitter and run normal form validation and submit listeners. Invalid registration arguments now raise `{invalid_option, passkey, Key, Reason}`.

- WebAuthn validates server options and stored passkey fields separately from browser answers. Catch `{invalid_option, webauthn, Key, Reason}` for configuration mistakes. User identifiers must contain 1 to 64 bytes.

- `zev_supabase_web:install_storage/1` now installs durable token stores configured through `new/1`. Replace `invalid_supabase_require_options` with `{invalid_option, supabase_web, Key, Reason}`. Browser integrations can read the canonical origin through `zev_session:origin/1`.

- Supabase distinguishes invalid request arguments from transport failures, connects to IPv6 literals over TLS and bounds sign-in credentials. Malformed provider headers return `invalid_response`.

- PostgreSQL TCP connections now require `ssl => required` and `{verify, verify_peer}` in `ssl_opts`. Unix sockets remain supported. For a non-map configuration, replace `{error, invalid_options}` with `{error, {invalid_option, postgres, options, expected_map}}`. A replica session or non-UTF-8 server returns `replica_session` or `unsupported_server_encoding`. Offline migrations can raise `statement_timeout_ms` on a dedicated connection.

- The board example verifies PostgreSQL TLS during setup, recovery and
  fault tests. Run `escript scripts/test_postgres --board` for a disposable
  fixture or supply `BOARD_TEST_PG_CA` with your local test settings.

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

## Upgrade

Stop the development server. In the app directory, preview the changes,
then apply them.

```sh
bin/zev upgrade 0.15.0 --dry-run
bin/zev upgrade 0.15.0
```

The second command updates the app's direct Ze'ev dependencies, refreshes
the lockfile and runs the tests. Check the results and review `rebar.config`,
`rebar.config.script` if present, and `rebar.lock` before committing.
Restart the development server and rebuild any packaged releases.
Updating Homebrew changes only the global CLI.
