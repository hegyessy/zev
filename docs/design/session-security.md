# Sessions, CSRF, and browser APIs

Audience: Contributors and adapter implementers; design decisions and pending work. User-facing guidance lives in the [documentation site](http://localhost:8080/).

Status: initial implementation included in `v0.1.0-alpha.4`.
Updated 2026-10-04. See the [usage guide](http://localhost:8080/docs/sessions)
and the [HTTPS deployment guide](http://localhost:8080/docs/https-deployment).
This document records design requirements; it is not a security certification.

Implemented: bounded supervised memory storage, conditional commits, renewal,
revocation, expiry, HTTP sessions, synchronizer-token CSRF, explicit CORS, HTML
and JSON flows, and browser/contract tests. Alpha.7 also includes
an [optional durable Mnesia session adapter](durable-sessions.md).
Remaining: provider integrations, deployment-specific verification,
and independent security review. Local HTTPS and cross-site checks now cover
Chromium and WebKit.
These packages are intentionally
optional; the default bundle has no new mandatory auth dependency.

## Purpose and client model

Make secure browser sessions usable from both HTML pages and JSON handlers.
Templates, a particular frontend framework, and Mnesia must remain optional.
Authentication establishes identity; authorization decides what that identity
may do. Sessions provide continuity between requests, not either policy by
themselves.

| Client | Intended integration |
| --- | --- |
| Server-rendered browser app | HttpOnly session cookie; hidden CSRF form field |
| SPA using cookies | Same session system; CSRF request header; JSON errors |
| API using bearer credentials | Explicit, separate authentication middleware; no fallback to cookies |

A SPA does not require JWTs. Cookie authentication remains available to it.
Bearer authentication is an extension point, not an OAuth/JWT implementation in
this milestone. A route that accepts both cookies and bearer credentials needs
an explicit policy; merely receiving `Authorization` must never disable CSRF.
OWASP recommends narrowly scoped CORS permissions for APIs; the browser's
credentialed CORS rules are defined by the Fetch standard.
[REST guidance](https://cheatsheetseries.owasp.org/cheatsheets/REST_Security_Cheat_Sheet.html#cors),
[Fetch CORS protocol](https://fetch.spec.whatwg.org/#http-cors-protocol).

## Session decisions

Use opaque, server-generated IDs and server-side data. OWASP's session guidance
supports strict ID acceptance, renewal after authentication changes, expiry,
and server-side invalidation. Ze'ev's concrete choices are:

- Generate 32 random bytes with OTP `crypto`; use one canonical encoding.
  Reject malformed or duplicate session cookies. Never accept IDs from URLs,
  form fields, or arbitrary headers. Unknown IDs cannot create records under
  an attacker-selected key.
- Store a hash of the ID as the lookup key. Keep session metadata separate from
  application data. Namespace records by application, including when stores
  are shared. No conversion of client input into Erlang atoms or terms.
- Renew the ID and CSRF token when establishing a login or changing privileges.
  The helper replaces session data explicitly instead of preserving every
  anonymous value. Application authentication code must invoke that helper;
  the framework cannot infer that an arbitrary field change is a login.
- Revoke server-side on logout and expire the matching cookie. Enforce idle and
  absolute deadlines when reading AND committing. Suggested initial defaults:
  30 minutes idle, 8 hours absolute; configurable application policy.
- Allocate sessions only for routes requesting session state or CSRF setup.
  Static files, health checks, and unrelated APIs do not create sessions.
- Bound session size, total records, and expiry cleanup work. Exhaustion must
  return a controlled error, not grow memory without limit or evict active
  sessions silently. The memory backend has configurable limits and monotonic
  expiry covered by contract tests. Persistent adapters must define their own
  clock/restart policy.

[OWASP session lifecycle](https://cheatsheetseries.owasp.org/cheatsheets/Session_Management_Cheat_Sheet.html#session-id-life-cycle).

## Cookies and deployment

Proposed production cookie: application-specific `__Host-` name, `Secure`,
`HttpOnly`, `Path=/`, no `Domain`, and explicit `SameSite=Lax`. A session cookie
need not contain an expiry date; server deadlines remain authoritative.
Cookie prefixes and SameSite behavior are described in the
[HTTP working group's cookie specification (work in progress)](https://httpwg.org/http-extensions/draft-ietf-httpbis-rfc6265bis.html#section-4.1.3).

Require an explicit public origin for browser security policy. Do not infer it
from an untrusted Host, Origin, or forwarded header. HTTPS may terminate at a
reverse proxy: that arrangement must be configured deliberately, with access to
the internal listener restricted to known peers. The initial
implementation never uses forwarded headers to derive an origin or security
policy. Ze'ev currently has no built-in TLS setup; a cookie
flag alone does not turn its HTTP listener into HTTPS.

Local HTTP development needs a clearly named opt-in mode, a different cookie
name, and a configured loopback origin. It must never be enabled by inspecting
the request's Host header. Different development ports still share a host's
cookie space, so cookie names and store namespaces must distinguish apps.

For SPAs, distinguish *origin* (scheme, host, port) from *site*. A frontend on a
different port is cross-origin even when SameSite cookies permit its requests.
Truly cross-site cookies need `SameSite=None; Secure` and may still be blocked
by browser privacy settings. Prefer a same-origin deployment or frontend proxy
where practical; do not promise that CORS overrides cookie restrictions.
[Cookie scope](https://httpwg.org/http-extensions/draft-ietf-httpbis-rfc6265bis.html#section-8.5),
[browser cookie policies](https://httpwg.org/http-extensions/draft-ietf-httpbis-rfc6265bis.html#section-7.1).

## CSRF decisions

Use a synchronizer token stored with the session. This replaces the demo's
signed double-submit cookie approach. OWASP recommends synchronizer tokens for
stateful applications and supports custom headers for API clients.
[OWASP token guidance](https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html#token-based-mitigation).

The Ze'ev integration will:

- Generate an independent random token; never expose the session ID as the token.
  Keep it stable within a session so multiple tabs and the Back button work.
- Require the token for every method except GET, HEAD, and OPTIONS. Applications
  must not perform business mutations in GET handlers. Protect login and logout
  submissions too. Other methods, including custom methods, are not exempt.
- Accept a hidden `csrf` field for URL-encoded forms or `X-CSRF-Token` for JSON
  requests. Reject ambiguous/multiple values. Never take tokens from a query
  string or require the session cookie to be readable by JavaScript.
- Keep JSON bodies intact for handlers; CSRF should not require a JSON parser
  or know the application's payload shape. Form parsing remains bounded.
- Compare tokens using OTP's constant-time comparison. Use Origin checks, with
  a strict Referer-origin fallback, as an additional browser defense. Missing,
  malformed, or `null` origins fail closed on unsafe cookie-session requests
  unless a documented non-browser integration explicitly supplies another policy.
- Expose a token through template context or an explicitly registered JSON
  bootstrap route. Token responses use `Cache-Control: no-store`; no automatic
  public token endpoint and no JSONP support.

HTTP's safe-method semantics are defined separately from the response format;
returning JSON does not make a mutating request safe.
[HTTP method semantics](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.1).

## Cross-origin SPA flow

For an explicitly allowed frontend:

1. JavaScript fetches the app's CSRF bootstrap route with credentials enabled.
2. The response establishes an anonymous session if needed and returns its
   CSRF token, not its session ID. Browser JavaScript cannot read the HttpOnly
   cookie but can read the allowed JSON response.
3. Mutating requests send the cookie automatically and the token in a header.
4. Successful login renews the session and token. The client receives or fetches
   a fresh CSRF token. An old tab gets a clear rejection, never a bypass.

CORS is an independent optional package. Set the site's `cors` option to
apply one policy both to application responses and to early 413/408 responses
sent by Ze'ev; lower-level sites can wire `zev_cors:middleware/1` and
`zev_cors:early_error_headers/1` with the same options. Its allowlist contains
exact origins, methods, and headers. Credentialed responses cannot use a wildcard
origin. Set appropriate `Vary` headers, including on errors; never reflect an
unvalidated origin. Preflight requests do not need a session or CSRF token and
must not allocate either. Cross-origin failures still need usable JSON responses
for allowed origins. CORS controls browser access to responses; it is not
application authorization or a substitute for CSRF protection.
[Credentialed CORS](https://fetch.spec.whatwg.org/#cors-protocol-and-credentials).

## Storage contract and concurrent requests

The store is a security boundary. A plain get/put/delete adapter is insufficient.
It needs atomic create, conditional update, renewal, revocation, and expiry
checks. Backend implementations must pass the same contract suite.

A loaded session carries a version. Updates must target that existing version;
no upsert when an ID is missing, expired, or revoked. Renewal atomically retires
the old ID and creates the new one. A late response must not resurrect a logged
out session, extend a retired ID, or overwrite newer session data. Ordinary reads
must not reissue an old session cookie after a concurrent renewal. A request
that only read keeps its response when a concurrent save moved the version: its
touch changes nothing, because that save already extended the live session. It
still conflicts once the ID is missing, expired, revoked or renewed. A logout
that loaded a live ID needs a confirmed revocation. If that ID disappeared
during the request, a renewal may have created a new session. Return 409
without changing the cookie. A logout that starts with no live session can
still remove the stale cookie. Responses
already sent can arrive out of order at the browser; overlapping transitions
may still require a fresh login/bootstrap. The guarantee concerns server-side
state and conditional commits, not control over network delivery order.

These concurrency rules are Ze'ev design decisions. Conflicts should produce a
controlled response rather than rerun a handler that may already have performed
a business action. Logout cannot retroactively cancel an already-running
handler. Applications requiring revocation checks at the business transaction's
commit need an explicit integration; session middleware alone cannot guarantee
that atomicity across unrelated databases or external services.

The supervised, bounded memory store remains the default. The optional Mnesia
adapter implements the same contract, with explicit setup and documented
startup and durability behavior. Store failure is distinct from an unknown
session: an outage must not log users into a replacement session or turn failed
writes into success. Backend error terms containing session data must not leak
into ordinary Logger/OTP crash reports.

## HTTP integration and developer experience

Keep session internals outside `state`, since that map is exposed to templates.
Only a deliberately assigned CSRF token and selected application values belong
in template bindings. IDs, store references, and internal metadata stay private
to middleware context. Trusted application code still has access to its process;
this is accidental-disclosure prevention, not a sandbox against app code.

The helpers read from context and attach changes to the returned
response. Middleware must commit those changes before sending headers or a
success body, and strip internal response metadata before transport. Discard
pending session changes if a handler/rendering step throws. Explicit queued
operations commit on normally returned responses regardless of status, so a
401 can revoke a session and a rendered 422 form can establish its CSRF session.
An error response with no queued operations never creates or refreshes a session;
CSRF rejections queue no operations. Render-tuple support
uses explicit response metadata forwarded after successful rendering; do not
use the process dictionary to make
updates appear mutable. No passwords or credentials in the preference demo.

A browser route's processing order is: origin/CORS policy, session resolution,
route authentication when applicable, CSRF/authorization, then handler. Login
routes allow anonymous sessions but still require CSRF. Preflight exits early.
Response formatting is configurable without changing the validation rules:
HTML forms can show a helpful message, JSON handlers get stable error codes.
Use 401 for required authentication, 403 for CSRF/origin rejection, 409 for a
session update conflict, and 503 for storage unavailability. Do not redirect API
clients to a login page automatically.

SameSite, HttpOnly, and CSRF cannot prevent malicious same-origin JavaScript
from acting as the user. Existing output escaping and browser policy remain
necessary. Session IDs and tokens must not appear in logs, URLs, diagnostics, or
public cache entries. OAuth, password verification, and account authorization
remain distinct integrations; if OAuth is added, follow its current
[security best practices](https://www.rfc-editor.org/rfc/rfc9700.html).

## Acceptance tests before shipping

| Scenario | Required result |
| --- | --- |
| Invented ID, malformed encoding, duplicate cookie names | Never adopt or authenticate the supplied ID |
| Token from another session; duplicate or conflicting token sources | Reject before the handler runs |
| POST/PUT/PATCH/DELETE/custom method, HTML and JSON | Identical protection; JSON body preserved |
| Login renewal; old cookie and token replay | Old credentials rejected |
| Logout while another request saves/touches/renews | No resurrection or old-cookie overwrite |
| Two writes from the same session version | Defined conflict behavior; no lost update or automatic handler replay |
| Read overlapped by a save from the same session version | Reader's own response; the save is neither overwritten nor extended |
| Idle/absolute expiry at read and commit boundaries | No deadline extension or stale write after expiry |
| Store crash, timeout, capacity or oversized data | Bounded failure; no new authenticated session or false success |
| Missing/spoofed/null Origin, Referer, forwarded headers | Follow configured trust policy; never derive trust from client input |
| Allowed versus hostile frontend, including sibling subdomain | Exact CORS rules; hostile writes rejected even if cookies arrive |
| Preflight without cookies, unsupported method/header | Allowed preflight works; unapproved permissions rejected; no session allocation |
| Same-host different-port apps | Namespaces and cookies do not authenticate the other app |
| Handler/render error and sensitive diagnostics | Pending writes discarded; credentials absent from responses and logs |
| Multiple tabs, Back button, token renewal | Predictable success or explicit expiry/retry guidance |
| Development reload and full runtime restart | Behavior matches chosen store; no silent backend switch |
| Browser tests with two real origins | Cookie, credential, preflight, and error behavior verified in a browser |

Tests must include both socket-free middleware checks and real HTTP/browser
flows. Security review and implementation are separate deliverables: this
specification does not certify the current demo or a future implementation.

## Experimental streaming responses

The experimental [SSE API](server-sent-events.md#session-and-html-boundaries)
commits session middleware before opening a response and rechecks the session
without extending idle expiry. Its session guard complements application-owned
record authorization; the public directory demonstration is not a private-data
authorization example. The design records the revocation interval and the need
to clear previously displayed private content in the client.

## Durable session adapter (alpha.7)

The optional `zev_session_mnesia` implementation and focused restart demo are
documented in [the durable session design](durable-sessions.md) and the
[Durable sessions guide](http://localhost:8080/docs/durable-sessions). Memory
remains the default; persistence does not add authentication or clustering.
