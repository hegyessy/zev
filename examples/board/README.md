# Recover a committed board move

Run `rebar3 compile` and `examples/board/check` from the repository root
on OTP 28. This tests SQLite on disk. For PostgreSQL 17, use a disposable
local server. The tests create and drop a random schema in the postgres
database using its postgres account.

On macOS with Apple container 1.5+ running, OpenSSL, Deno 2 and the browsers
installed as described below, run `escript scripts/test_postgres --board`.
It provisions a temporary TLS server, checks that an unrelated CA is
rejected, then runs the store and browser checks. Expect an unknown-CA
report during that negative test and a final “PostgreSQL board checks passed.”

To use your own disposable fixture, set `BOARD_TEST_PG_PORT`,
`BOARD_TEST_PG_PASSWORD` and `BOARD_TEST_PG_CA` (a path to the trusted PEM
CA file) before running `examples/board/check` and `examples/board/verify`.
The fixture connects to 127.0.0.1 and verifies a certificate for
`localhost`, including through the fault proxy. Unset those variables
to return to SQLite.

Each board database holds one card. A move includes a 16–64 character
operation key, expected revision and destination. A client should generate
a fresh random UUID for each intent and keep it until resolution. Never
derive this key from the transient socket request ID.

The card lock serializes writers. A single transaction writes the move
and its receipt. The authenticated actor and key select the receipt.
Authorization runs after taking the lock, including on retries. Identical
input recovers the original result even after later moves. Changed input
returns `key_reused`. A new key against an old revision returns `conflict`.
After losing a reply, check the receipt and refresh the current view.
A missing receipt can mean a transaction is still in progress. Never
automatically issue a replacement write. Keep the same key and input if
the user chooses to retry. Receipts are retained for the life of the board.

The grant check runs while holding a lock. Keep it short and independent
of the board database. A competing write can return `busy`. An
`unavailable` result can follow a successful commit. Look up the receipt
before deciding how to proceed. A lookup can return `not_found`.
The key includes the actor ID encoded as reversible hex. Use stable opaque
IDs and treat the database and backups as private.

## Run the service

This reference service supports one active OTP node per board, one card,
and a roster of editors. Use a dedicated unprivileged account, a persistent
local filesystem and a stable node name. Build from a clean checkout with
OTP 28 and rebar3. The following example assumes your HTTPS reverse proxy
owns board.example.com and forwards to loopback on this machine.

```sh
umask 077
export BOARD_DIR="$HOME/board-state"
export BOARD_ORIGIN=https://board.example.com
export BOARD_DATABASE=sqlite
export BOARD_PORT=8090
export BOARD_SOCKETS=64
export BOARD_WRITES=120
mkdir -p "$BOARD_DIR/credentials"
rebar3 compile
examples/board/run build
examples/board/run install
examples/board/run serve
```

Run install offline to migrate and seed the card and initialize the Mnesia
session table. Use serve alone on restarts. For PostgreSQL set
`BOARD_DATABASE=postgres` before install and provide a private
`$BOARD_DIR/postgres.config` containing one Erlang term. Use the
`#{connection => Options, schema => Schema}.` shape from `zev_postgres`
with an existing dedicated schema and a primary using READ COMMITTED.
For TCP, set `ssl => required` and include `{verify, verify_peer}`,
the trusted CA and the expected server name in `ssl_opts`. See the
[PostgreSQL example](../../docs/site/priv/docs/snippets/postgres_store.txt). Keep the
migration role separate and restrict the serving role to normal reads,
writes and sequence use. The connection pool checks the schema at startup.

### Credentials and routes

Give each editor a distinct random 32-byte secret encoded as 64 lowercase
hex digits. With shell tracing disabled, use the following commands once
per editor. Transfer the token file through your secret manager and remove
it from the host. Do not use human passwords or reuse actor IDs.

```sh
umask 077
token=$(openssl rand -hex 32)
digest=$(printf %s "$token" | openssl dgst -sha256 -r | cut -d' ' -f1)
printf %s 'editor_01' > "$BOARD_DIR/credentials/$digest"
printf %s "$token" > "$BOARD_DIR/editor_01.token"
unset token
```

The file named by the digest contains only an opaque ID of 1–64 ASCII
letters, digits, underscores or hyphens without a newline. Remove the grant
to revoke it. Issue a new secret for rotation, never recreate a revoked one.
Grants are checked on login, HTTP reads, joins, commands, receipt reads,
pushes and heartbeats. Logout revokes that browser session. It does not
disable the editor's other credentials. A command authorized immediately
before revocation can still commit.

- POST the token as the raw body to `/login` from the configured origin.
  The response sets a Secure, HttpOnly, SameSite=Strict session cookie.
  GET `/board` for the latest state. POST an empty body to `/logout`.
  On HTTP 409, reload the board and check the current session before
  offering sign-out again. Another tab may have signed in.
- Use a bearer Authorization header for GET `/api/board` and POST
  `/api/moves`. Send a JSON object with `key`, `revision` and `column`.
  HTTP 200 includes `result` (applied or replayed) and `board`. Keep the
  same input on retry. HTTP 409 distinguishes key reuse from a stale
  revision. Apply rate limits to HTTP and socket handshakes at the edge.
- Open `/socket` via WSS on that origin. Use `/native` for native clients
  without cookies, Authorization or Origin. Include the token on each
  native join. Never put tokens in a URL. Only the native join takes a token.
- Join with `{"id":1,"op":"join","topic":"board"}`. A move looks like
  `{"id":2,"op":"move","key":"ce97d331-4cc5-4de0-8ab8-dc36ed499759","revision":0,"column":"doing"}`.
  Valid destinations are `todo`, `doing` and `done`. Query the original result
  with `{"id":3,"op":"receipt","key":"ce97d331-4cc5-4de0-8ab8-dc36ed499759"}`.
  The result is historical. Use the join snapshot or a fresh read for current
  state. Apply each push before sending `{"seen":N}` with its sequence.
  A two-second revision poll catches a missing post-commit notification.
  Notifications deliver current state and can coalesce intermediate moves.

### Operations

Terminate TLS at a trusted proxy on the same host. Restrict the public host
and allow only HTTPS and WSS. Preserve the Origin and Cookie headers and
forward HTTP/1.1 Upgrade and Connection on WebSocket requests. Disable caching
and request-body logging, limit sign-in and handshake rates per source, and
allow idle intervals longer than the 25-second heartbeat. Keep the internal
port and `/ready` private. There is no public cleartext mode.

Run serve under a process manager. Expect HTTP 200 from `/ready` after the
pool, card, receipt table, credential directory and session store become
available. The probe checks reads. A green response cannot guarantee the
next write will commit. Drain traffic on 503. Check
credential-directory permissions, disk capacity, clock accuracy, database
connectivity and pending migrations before restarting. The shared socket
limit includes unjoined clients on both routes. Native connections may
occupy at most half the slots, leaving room for authenticated browser
handshakes. A full socket budget gives
429 and leaves HTTP available. The service supervises the listener, socket
counter, database pool, reconciliation and session authority together.
Size the cap against measured store throughput. The limit is per instance.

Each editor has a fixed ten-second window starting with the first move.
`BOARD_WRITES` sets the number of attempts per window (1–10000, default
120). HTTP, native and browser sockets share the editor's budget, including
retries and rejected commands that reach the handler. Receipt reads remain
available. At most 1024 editor windows are retained. New editors throttle
if all slots are occupied until expired entries are swept. HTTP returns
429 with `Retry-After: 10`. Socket commands return `rate_limited`. Back
off before retrying and retain the operation key. The window resets on a
service restart and can admit bursts near a boundary. Keep edge limits on
connections, login and bearer checks.

Call `board_site:status().` in a trusted operator shell for readiness,
pool counts, open sockets and cumulative socket and write denials since
the gate started. The call omits editor IDs, credentials and raw errors.
There is no public metrics route.

Monitor database growth, expired sessions, connection failures, 429 and
503 responses. Back up card and receipt tables together. Stop traffic and
the service before a file copy. Test restores offline. A restore may lose
acknowledged writes or revive old sessions. Reconcile outstanding operations,
provision a fresh session directory and rotate grants before reopening.
There is no automatic failover or cross-node session replication.

### Verify crash recovery locally

Install the browsers with `(cd tools/browser && deno task browsers)` and run
`examples/board/verify`. The test uses the locked Deno harness, OpenSSL,
and a disposable TLS proxy. Browser trust exceptions apply only to that
test context. The proxy drops the reply. A native observer confirms commit
before the test kills the VM. Both browsers recover the original session,
verify the receipt and reject an altered retry. A second crash checks
server-side logout using the old cookie. The optional PostgreSQL variables
above also work with this suite. No external deployment is required.

### Database faults

The same verification command forces a receipt insert failure after the
card update. Both must roll back. It also temporarily renames the disposable
receipt table and checks that readiness drops to 503, then recovers to 200
after restoration. With the PostgreSQL test settings the harness also
disconnects all board database sockets through a local proxy, checks 503
responses during the outage and confirms replay after the pool reconnects.
Expect driver disconnect reports in this test. The harness leaves the
PostgreSQL server itself running. Set `BOARD_SOAK=1` with the PostgreSQL
test settings to hold all four connections offline for at least 60 seconds,
checking reads of readiness and rejected writes throughout the outage.

## WebSocket v1 recovery

The board opts into action close codes. The v1 request and push formats
and named-slot `ended` messages are unchanged. Keep the default legacy
setting for clients that only understand 1008.

| Code | Client action |
|---|---|
| 4400, 1003, 1007, 1009 | Stop and correct the request or frame size. |
| 4401 | Check the session over HTTP. Sign in again if access expired. |
| 4408 | Fix the missed join or credit deadline, then rejoin for a current snapshot. |
| 4429 | Back off with jitter and reduce the request rate. |
| 1006, 1011 | Check access and retry with a bounded delay. Handshake errors can look identical. |
| 1008 | Treat as ambiguous policy failure on legacy routes. Stop and check access. |

For an ended named slot, keep healthy siblings connected. Treat outstanding
writes on the ended slot as unknown and reconcile them by receipt after rejoin.
No close code guarantees rollback.

## Measure local fan-out

From the checkout root after compiling, with the same Deno and OpenSSL
prerequisites as the browser tests, run

```sh
examples/board/run build
deno run --config tools/browser/deno.json --frozen -A examples/board/bench.ts
```

The benchmark uses a disposable SQLite file or the PostgreSQL test settings
above. It opens 32 native connections under one editor and waits for all
initial snapshots. After one warmup it rotates the writer for 40 sequential
moves. Every move waits for all subscribers and checks readiness before
the next. An unexpected closure, timeout or incorrect result fails the run.

Set `BOARD_SOAK=1` for at least a minute of concurrent HTTP writes with
the same 32 WebSocket readers. This raises the fixture's per-editor limit
to 10000 writes per ten seconds. Each round races eight requests on one
revision. One must commit. The other seven must replay for duplicate keys
or conflict for distinct keys. The reply interval then measures the whole
batch. The run checks every reader before advancing.

The JSON line reports nearest-rank p50, p95 and maximum milliseconds from
sending each command to its reply and to the final reader observing that
revision. The second interval can end before the reply arrives. These are
loopback latencies with no TLS or reconnects on the measured path. They
do not measure saturation, parallel writers or deployment capacity.
