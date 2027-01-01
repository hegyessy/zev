# Watch a visit counter

From the repository root, use Erlang/OTP 28, rebar3 and Node.js 22 or later.

```sh
examples/channels/verify
```

Expect two dependency trees and two EUnit runs, each with one passing test.
The script creates separate temporary projects, copies local Ze'ev packages
into each project's `_checkouts` directory and removes the projects on exit.
The second project needs access to Hex or a populated rebar3 package cache.

1. [The Erlang consumer](zev_channels_consumer_tests.erl) groups two changes
   with `zev_batch:new(mailbox)` before starting any Ze'ev application.
   It starts `zev_channels` alone and switches from likes to visits while a notification
   is pending. It acknowledges that notification before rereading visits.
   The test then joins as an editor, increments visits, receives the reply
   and updated view, confirms receipt, leaves and waits for the worker to exit.
   Stopping the application also ends the direct event subscription.
2. [The WebSocket consumer](zev_websocket_consumer_tests.erl) adds
   `zev_websocket`, Cowboy, Cowlib and Ranch. It listens on a temporary
   loopback port. [The Node.js client](client.mjs) joins, increments visits,
   acknowledges the updated count and leaves through a real socket.

Both projects use [counter.erl](counter.erl). It updates a counter in an
in-memory Erlang table before publishing a notification. The fixed token
and public table are for this local test only.

## Use the browser client

The WebSocket consumer runs the raw exchange first, then repeats it using
the ES module returned by `zev_websocket:assets/0`. A separate frontend can
copy `zev-socket.js` and `zev-socket.d.ts` from the package's `priv` directory.
The [board service](../board/README.md) serves the JavaScript at
`/zev-socket.js`. After signing in, run this in the browser console on
the board origin.

```js
const { connect } = await import('/zev-socket.js');
const connection = connect('wss://' + location.host + '/socket', {
  async check() {
    const response = await fetch('/board', { signal: AbortSignal.timeout(3000) });
    if (response.status === 401 || response.status === 403) return false;
    if (!response.ok) throw Error('temporarily unavailable');
    return true;
  },
  onStatus(status, code) { console.log('connection', status, code); },
});
let current;
const board = connection.join('board', {}, {
  onState(state) { current = state; },
  onStatus(status, reason) { console.log('board', status, reason); },
});
```

Wait for `board ready` before sending a command. A push can arrive before
the reply. Use the latest view for display. Save the original intent and
key in application storage before sending if a page reload must be covered.

```js
const key = crypto.randomUUID();
const intent = { op: 'move', revision: current.revision, column: 'doing', key };
const outcome = await board.send(intent);
if (outcome.ok === true) console.log('committed', outcome.board);
if (outcome.ok === false) console.log('rejected', outcome.error);
if (outcome.ok === null) console.log('check receipt after rejoin', key);
```

After an unknown result, wait for readiness and call
`await board.send({ op: 'receipt', key })`. A missing receipt can still
mean work is in progress. The client never automatically resends commands.
A transport timeout, lost membership, missing reply or ambiguous
`unavailable` response resolves to `{ ok: null }`. Local validation,
capacity errors before sending and explicit application rejections use
`{ ok: false, error }`. Reserve `id`, `slot`, `topic`, `token` and `seen`
for the protocol. Give domain identifiers names such as `card`.

- `join` allocates a named slot. An ended membership rejoins independently.
  Calling `board.leave()` drops it. The last leave closes the connection.
  Leaving during a pending join discards its snapshot and releases the
  slot when the join finishes. Call `connection.close()` to stop everything.
- The connection reports `open`, `retrying` and `closed`. Each membership
  reports `ready`, `retrying` and `closed`. On a full reconnect the socket
  reports `retrying` and each rejoined member reports `ready` again.
- `onState(state, signal)` receives both snapshots and pushes in order.
  Await asynchronous application work and honor the abort signal before
  updating the UI. The client acknowledges a push after success. A throw,
  rejection or ten-second timeout discards the slot and requests fresh
  state. Patch formats and reconciliation belong to the application.
- Reconnects use jittered exponential delays with five retries by default.
  Set `retries` to 0–12. A stable connection or membership resets its
  respective budget after 30 seconds. `check(code)` runs before a reconnect.
  Return false to stop or throw to back off. Legacy 1008 stops retries.
  An access failure (4401) requires a successful check to retry.
- Native clients use `/native` and supply `token: () => currentToken()` in
  the connection options. A new transport requests a fresh credential.
  All memberships share it. Close the connection before switching users.
- The client enforces eight slots, eight outstanding commands per member,
  sixteen per connection, 4096 UTF-8 bytes per frame and 256 frames in a
  rolling second. A slow or disconnected client should read the latest
  view on rejoin. The server remains authoritative for these limits.

From the repository root after `rebar3 compile`, run the protocol tests
with the existing locked Deno configuration. The deliberate lost-reply
case logs one sanitized worker exit.

```sh
deno test --config tools/browser/deno.json --frozen --allow-run=escript --allow-net=127.0.0.1 experiments/channels/socket_test.ts
examples/board/verify
```
