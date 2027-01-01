# Recover a board on one port

For durable recovery and a supervised listener, use the [board service](../../examples/board/README.md).

This loopback experiment runs an HTTP board, a signed-in browser socket and
a native token socket on one Cowboy listener. One process owns a single
card. The native client observes the same board as the browser.

From the repository root, use OTP 28, rebar3 and Deno with the existing
Playwright browser setup.

```sh
rebar3 compile
(cd tools/browser && deno task browsers)
escript experiments/one_port/verify
```

The escript picks a loopback port and a fresh fixture secret. Each browser
test deliberately ends a channel worker after it commits a move. Expect
one sanitized callback error per browser. The test succeeds when the
browser gets no reply, rejoins using its existing session and sees one
revision change. A stale retry gets a conflict. Logout blocks another
write and a new connection. A fresh login checks the final HTTP state.

## How the routes work

- `/login` renews a memory session. `/board` reads that session and the
  current board. The login secret is for this disposable test only.
- `/socket` requires an exact Origin and an authenticated session.
  The server supplies the principal and a session guard. A join carrying
  a second credential fails. Check the guard at mutation as well as in
  the channel's authorization callback. Reconnect on session rotation.
- `/native` accepts a token on join. This route declines cookies, Origin
  and Authorization headers. Both paths use the same channel callbacks.
- The owner monitors the two admitted connections, including unjoined
  sockets. HTTP stays available at capacity. The pinned Ranch TCP
  transport defaults to a 30-second send timeout and closes on timeout.

## Scope

The card and sessions live in memory on one node. The revision protects
against a stale write while the owner lives. A missing reply leaves the
outcome unknown until the client reads fresh state. There is no durable
receipt, automatic replay, or recovery across server restarts. The test
uses the current protocol and close codes. Production use would also
require TLS, real authentication and shared capacity management.
