# Ze'ev 0.12.0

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
  ignores unrelated cookie values. See the [sessions guide](https://hegyessy.github.io/zev-docs/docs/sessions/).

- **Passkey forms.** Replace placeholder sign-in IDs with
  `zev_passkey:start()`. Keep `zev_passkey:start(UserId)` for registration.
  Save the ceremony with `zev_passkey:keep/2`. Reload open forms after
  deployment. Each verification attempt consumes the challenge, so show
  a fresh form after a failure. The new
  `zev_session:take/2` commits immediately in the handler, independently
  of queued response edits. See the [authentication guide](https://hegyessy.github.io/zev-docs/docs/auth/).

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
  identity on that node. See the [channels guide](https://hegyessy.github.io/zev-docs/docs/channels/)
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

## Upgrade

From the app directory, run `bin/zev upgrade 0.12.0 --dry-run`, then `bin/zev upgrade 0.12.0`. The command updates every direct Ze’ev package, refreshes the lockfile and runs the app's tests. Review and commit `rebar.config`, `rebar.config.script` when present, and `rebar.lock`. Updating Homebrew only upgrades the global CLI.

Apply any configuration or data steps described above, then restart development servers and rebuild packaged releases. See the [upgrade guide](https://github.com/hegyessy/zev/blob/v0.12.0/README.md#upgrade-an-app).
