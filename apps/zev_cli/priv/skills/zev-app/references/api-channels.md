# JSON APIs and channel clients

Check project pins and `bin/zev help` first. Use a matching CLI and runtime.
For existing projects inspect routes and preview each change with `--dry-run`.

- `bin/zev g api messages` generates a public, stateless GET and POST at
  `/api/messages`. Use `--no-route` with custom route builders.
- `bin/zev add channels` adds `zev_channels` and `zev_websocket`.
  `bin/zev g channel updates` includes this setup and a native endpoint
  at `/socket/updates`. Use `--manual-setup` when managing dependencies
  and OTP applications by hand. Implement verification and authorization
  before allowing joins. Run `bin/zev test` after generation.

## Boundaries

Use `zev_api:json_body/1` for JSON. Return its error response directly.
Use `zev_api:invalid/1` with a public field map for 422. Use
`zev_api:failure/2` for other explicit failures. Set `early_errors => json`
and `error_handler => fun zev_api:framework_error/1` for a JSON site.
Keep HTML defaults on mixed sites unless the app deliberately changes them.
Test status, public error codes, Allow on 405 and diagnostic IDs on 500.

Use `zev_api:require_bearer/1` with a token verifier on native HTTP routes.
Parsing alone grants no access. Use `zev_api:require_session/1` after
session middleware with an authority resolver. Return `{ok, Principal}`,
`denied` or `{error, unavailable}`. Read `zev_api:principal/1` downstream.
Keep CSRF checks on unsafe browser methods. Supabase routes can use
`zev_supabase_web:require(#{auth => bearer, errors => json})`.

## Sockets and recovery

Use TLS. Keep tokens out of URLs, logs and snapshots. Separate native
token joins from browser upgrades with an exact origin and checked session.
Recheck access on joins, pushes and commands, including after waiting for a
database lock. Share a command handler and verifier across transports.

Serve the client from `zev_websocket:assets/0`. Use `connect` and `join`,
bound retries and close on teardown. Opt into `close_codes => actions` for
clients that understand them. Treat a send result of `{ok: null}` as
unknown. Retain a stable operation key until resolved. Commit receipts
with writes, scope them to the actor, and notify subscribers after commit.
Check replay, stale revisions, grant revocation, lost replies and recovery.
See `examples/board` in the matching framework checkout.
