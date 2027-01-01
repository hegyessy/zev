# Server-sent events: user scenario and prototype

Investigation from October 2026.
Introduced in v0.1.0-alpha.7 as an experimental API. The original prototype left
deployment and private-data authorization follow-ups; the October 19 local
private-access evidence is recorded below. Local Caddy proxy and capacity
results are summarized below.
Hosted deployment validation remains open,
and inclusion in an alpha release does not establish production readiness.

## Benefit and success criteria

Alice views a teammate's card while Bob edits the teammate in another browser.
Alice sees the new saved card without a page refresh or loss of her notes. If her
connection drops during another edit, reconnecting brings her to the latest saved
state. If Alice and Bob both edit the record, the losing save retains its draft
and reports a revision conflict.

Development reload exercises the same transport every day: a successful resource
update reaches open pages immediately, while dirty forms and POST-rendered pages
still wait for the user's reload button. A runtime restart must recover even when
the watcher changes its random endpoint prefix.

## Chosen contract

- `zev_sse:response(Topics, Snapshot)` returns an ordinary response map with a
  stream descriptor. `Snapshot` is a zero-argument, read-only callback returning
  `#{id => Binary, event => Binary, data => UTF8Iodata}`, or `close`.
- `zev_events:publish(Topic)` invalidates a topic. It carries no visitor data,
  session identifiers, or arbitrary event payload. The server rereads the saved
  state, renders it, and sends the result to each authorized subscriber.
- Applications choose topics, usually tuples such as `{directory_member, Id}`.
  There is no endpoint accepting a browser-supplied list of topics.
- The response passes through the complete middleware chain before transport
  subscribes or sends headers. Cookies, CORS and other response headers finish
  normally. `HEAD` returns headers without subscribing or invoking the snapshot.
- Subscribe before reading current state. Clear the pending notification before
  each subsequent read, so saves concurrent with rendering schedule another read.
- Send current state on every connection, even when `Last-Event-ID` matches.
  Within a connection, identical frames are suppressed. IDs are opaque state
  versions, not sortable sequence numbers. Missing, old, or invented event IDs
  cannot request historical or otherwise unauthorized data.

This deliberately implements state synchronization. It is unsuitable for an audit
trail, a payment notification queue, or any workflow that must deliver every event.
A committed change and its invalidation are not one database transaction: heartbeat
reconciliation catches missed notifications while the database remains authoritative.

## Ownership and bounds

The experimental transport lives in `zev_web`; frame construction and the response
contract live in `zev_http`. Starting `zev_web` also starts `zev_channels`, which owns the supervisor, private `pg`
membership scope, and a node-local notifier that owns an ETS subscription table.
The supervisor starts membership before the notifier and restarts both if either crashes.
Cowboy owns connection processes; the notifier does not own their HTTP lifecycle.

Each subscriber has one atomic pending flag shared across its topics. Publishers
send at most one outstanding wakeup; they cannot append unbounded event payloads
to a slow subscriber's mailbox. A subscriber can follow at most 16 topics, each
at most 256 bytes as an Erlang external term. There are at most 1,024 active
subscribers per node, in addition to the listener's connection limit. These are
prototype limits, not a per-user quota or a capacity recommendation.

A rendered frame is at most 64 KiB, including framing. IDs and event names are
UTF-8, at most 256 bytes, and cannot contain CR, LF or NUL. Data lines are prefixed
individually after CR/LF normalization. Invalid output closes the stream without
exposing callback arguments or application data in an error response.

A heartbeat runs every 10 seconds, also rereading state and authorization. A
connection rotates after five minutes. A watchdog monitors the request process,
bounds each snapshot/write to five seconds, and provides a hard lifetime deadline
five seconds beyond normal rotation. Abrupt disconnects remove the watchdog and
subscription through process monitors. The active stream's Cowboy idle timeout is
its maximum duration plus ten seconds; normal requests keep their existing limits.
A request killed during a stalled write can leave transport cleanup to Cowboy;
this is not a promise of instantaneous socket closure.

Notifier failure closes its subscribers; reconnecting rejoins the new notifier
and reads current state. Resource refreshes preserve connections and resolve fresh
resources in the example. Listener/app shutdown closes its owned connections.
There is no durable queue, distributed delivery guarantee, or graceful rolling
multi-node drain protocol in this slice.

## Session and HTML boundaries

Session middleware commits before any bytes leave. Streams may read a session or
explicitly use `zev_session:ensure/1` to bind a new session, but cannot queue session mutations.
Writes remain ordinary CSRF-protected form submissions. Every snapshot rechecks an
existing session's hashed key and version without touching its idle deadline.
Logout, expiry, renewal, any session-data revision change, or a backend failure
closes the stream on the next check. A frame already authorized/in flight cannot
be recalled; this is not instantaneous revocation.

Session validity does not establish record permissions. Private applications must
authorize the routed record initially and pass an `authorize => fun() -> Boolean`
option that checks current application permissions. That callback is composed with
the session guard. Both run before rendering and again before a changed frame is
sent; a snapshot equal to the last frame sent is not sent again and gets no second
check. Keep callbacks read-only and avoid
capturing entire requests or template snapshots. The working example intentionally
uses the original directory's public records; it does not implement authentication.

GET streams do not perform writes. Existing exact-origin CORS policies and cookie
settings still apply; the stream does not grant new cross-origin access. Application
Origin policies remain middleware concerns, not values inferred from `Host`.
Development endpoints retain their random per-watcher prefix and expose only a
resource version. Their script uses the existing CSP nonce policy and same-origin
connections. They disappear when the watcher is disabled.

The browser swaps HTML only into a display-only card container. HTML comes from the
existing Mustache template with escaped record values. No form is inside the swap
region. A private app must also clear previously displayed private content when
its authorization ends; closing a stream alone cannot erase a browser's old DOM.

## Reconnection and development fallback

The server emits `retry: 1000`. Reconnection always synchronizes current state;
there is no replay buffer. Development reload listens for the `reload` event and
compares its version with the rendered page's version. On connection errors, a
safe GET of the current page can discover the new watcher's script and endpoint.
That response is parsed, not executed. Dirty and POST pages retain their original
notice/button behaviour, including after a whole-runtime restart.

The one-release polling fallback remains selectable through:

```erlang
zev_dev:stop(my_app).
zev_dev:start(my_app, "/absolute/path/to/my_app", #{reload_transport => polling}).
```

Use `sse` (the default) to switch back. An open page must be refreshed after
changing modes. Browsers without EventSource use polling. No new CLI flag is
introduced for this temporary switch. The application example handles explicit
browser offline/online events and retries terminal connection errors as well.

## Deployment findings and unverified limits

The current adapter explicitly enables HTTP/1.1. Multiple tabs compete for browser
connections to an origin, commonly around six, so keep one stream per page and
avoid adding one stream per card. An HTTP/2 frontend proxy can multiplex browser
streams, but the current upstream remains HTTP/1.1. HTTP/2 is not unbounded capacity.
The prototype's card demo disables dev reload so it does not open a second stream.

Responses use `text/event-stream; charset=utf-8` and `Cache-Control: no-store`.
The Ze'ev transport does not install a compression stream handler, and the stream
validator rejects `Content-Encoding`. Proxies must avoid buffering/caching these
responses and must permit heartbeats and long responses. Compression or a CDN
outside Ze'ev requires its own latency verification.

The October 19 local investigation used
pinned Caddy 2.11.7 with HTTPS/HTTP/2 downstream and HTTP/1.1 upstream. Its
repeatable opt-in command measures initial/update delivery, heartbeat and
cancellation, bounded capacity, resource reload, reconnects, proxy/backend
replacement and eight-tab Chromium/WebKit behavior. It also defines a bounded
drain policy and distinguishes raw EventSource's fixed retry from the existing
live component client's randomized exponential retry. These observations do not verify
every Caddy configuration, longer mixed workloads or a hosting provider.
A later check against a disposable app on Railway
measured raw GET/POST delivery, eight HTTP/2 tabs in each browser, a 65-second POST,
and clean five-minute GET rotation with fresh reconnection. Railway's
[network specifications](https://docs.railway.com/networking/public-networking/specs-and-limits)
still provide the inactive/absolute response limits; the probe did not measure
those limits or replacement behavior. Keep the API experimental pending those
checks and longer workloads.

The frame/reconnection contract follows the
[HTML EventSource specification](https://html.spec.whatwg.org/multipage/server-sent-events.html).
Cowboy transport behaviour was checked against the pinned 2.19.0 source, including
`cowboy_loop`, flow-controlled `stream_body`, and per-stream idle options.

## Alternatives considered

| Approach | User benefit | Reason for this slice's choice |
| --- | --- | --- |
| SSE with current-state snapshots | Live cards recover after missed edits | Chosen: fits server-owned state and ordinary forms |
| SSE with event replay | Can recover intermediate events | Adds ordering, retention and gap semantics this scenario does not require |
| WebSockets | Bidirectional interactions over one connection | This scenario already has a protected write path; the extra protocol is unnecessary |
| Long polling | Works through some restrictive infrastructure | More request turnover and reconnection logic; possible later fallback |
| Keep one-second polling | Simple existing reload behaviour | Retained as an option while the new path matures |

Neither htmx nor Datastar is required. A future client adapter must agree on event
names and fragment/target conventions; this prototype does not claim wire-level
compatibility with either library's custom protocol.

## Verification and follow-ups

EUnit exercises framing injection/UTF-8/size limits, middleware headers/cookies,
HEAD, method rejection, stale IDs, subscription races, topic fan-out coalescing,
authorization closure, lifetime cleanup, slow readers, and notifier restart.
Session tests cover guarded reads without idle extension, ensure, logout, renewal,
expiry, and rejection of stream-side session mutations.

The real-browser scenario covers two independent contexts, saved edits, escaped
record values, offline catch-up, unchanged notes/navigation, revision conflicts,
CSRF and strict CSP in Chromium and WebKit. Generated-app reload tests cover both
engines, template/CSS/code changes, failed builds, dirty/POST pages, stale event IDs,
whole-runtime restart, changed endpoints, and explicit polling fallback.

Run `rebar3 eunit` and `escript scripts/test_sse`. Browser tests require
Deno and the pinned Playwright Chromium and WebKit builds; see
[Browser test tools](../contributing/documentation.md#browser-test-tools).
`PLAYWRIGHT_BROWSERS_PATH` can point to a temporary browser cache. Package tests
must also verify `zev_http`, `zev_web`, `zev_session`, and `zev_dev` independently.

Before treating the API as production-ready, complete
deployment and capacity validation. Local private-record authorization coverage,
including browser-level logout and permission changes, is recorded below.
Review public API naming/package placement and polling removal only after
experience with this prototype.

## Live component integration

The optional `zev_live` library uses POST to establish a streamed response and
separate POST requests for each component’s ordered events. The document shares
one stream. Each component owns its own process. Session and CSRF handling stays
in the ordinary HTTP middleware pipeline. See the [live member editor tutorial](../site/priv/views/docs/live-member-editor.md)
for the current authoring and recovery contract.

SSE options now accept an optional static `unauthorized` event, using the same
`#{id, event, data}` shape and byte limit as snapshots. Explicit authorization
failure emits this event and closes, even before the initial snapshot. A failure
after snapshot evaluation never emits that protected snapshot. Exceptions and
snapshot failures remain reconnectable closure; existing callers without the
option retain their previous behavior. Keep the static denial event free of
protected data. `zev_session:guard/1` exposes the existing session-version check
without touching idle expiry, for application-owned long-lived processes.

Live components can raise `max_event_bytes` above the default 64 KiB, up to 16 MiB,
and set `work_timeout_ms` (default 5,000) for snapshot and write work. The live
library derives its frame budget from configured rendered bytes and aligns the
stream deadline with its callback deadline. Ordinary SSE callers retain the
existing defaults. The `zev_channels` setting `max_subscribers` (falling back to `zev_web`)
(default 1,024) configures the notifier's node-wide admission bound; restart the
application after changing it. Keep that bound and the HTTP listener's limits
consistent with the application's connection budget.

### Private live acceptance fixture (source preview, October 19, 2026)

`escript scripts/test_live` now includes a separate, password-authenticated todo
fixture with two users, per-record grants and current roles. It uses the actual
live component client behind local HTTPS with strict CSP. Its browser assertions cover
private updates and writes, anonymous and cross-record attempts, invented or
leaked connection IDs, grant/role loss, logout, renewal, session-store outage,
and idle expiry while heartbeat checks continue. Access loss must clear both
protected regions and preserve an unrelated draft outside them. Server-side
controls are disposable files, never application HTTP endpoints.

The client uses the typed `zev-ended` event for session loss. Each component
can also lose permission independently. The fixture records elapsed
time from local revocation to cleared content and allows a 3.5-second test
deadline for the one-second check plus scheduling and local delivery. That is a
test bound on a responsive local system, not a universal revocation guarantee:
stalled callbacks/network delivery and already-sent frames remain outside it.
Session-store failure ends access without automatically retrying private
subscriptions; a fresh HTTP request can establish access after recovery.

Verified on October 19 using OTP 28.4.1 on macOS,
Chromium 153.0.8010.12 and WebKit 26.6. The complete `scripts/test_live` check
passed: independent library consumption, the canonical generated application,
the authenticated HTTPS fixture, and the source-hidden relocated release.
Prepared client assets passed GET, HEAD, ETag/304 and gzip checks. All 1,002
root EUnit tests and the full distribution integration also passed.

Measured time from each local change to both protected regions being cleared:

| Change | Chromium (ms) | WebKit (ms) |
| --- | ---: | ---: |
| Record grant revoked | 950 | 951 |
| Role revoked | 1,047 | 1,058 |
| Logout | 1,055 | 1,054 |
| Session renewal | 1,054 | 1,054 |
| Session-store outage | 1,048 | 1,053 |
| Idle expiry, with a 20,000 ms timeout | 20,056 | 20,083 |

Idle expiry is measured over the idle lifetime rather than from an explicit
revocation command. Heartbeat checks did not extend that lifetime. Both engines
also passed private-record isolation, forced TLS-stream reconnection without
write replay, fresh access after store recovery, strict CSP, and preservation
of an unrelated draft outside the protected regions.

These are observations from one responsive local run, not a statistical bound
or a hosting guarantee. The repeatable command retains its per-engine timing
output in Common Test logs under `tools/integration/_build/test/logs/`.
Deployment/proxy capacity remains separate work.
