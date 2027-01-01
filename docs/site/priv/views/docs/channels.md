An Erlang service, a terminal client and a [Live page](/docs/live-components#shared) can share one board. Each user gets an authorized view. A command gets its own reply even when several updates arrive together.

## Run the example {#start}

Use a checkout of Ze'ev 0.14.0. From its root with Erlang/OTP 28, rebar3 and a C compiler for SQLite, run these commands.

@snippet channels_run "Terminal · repository root" terminal

Keep the server running. It prints a port and disposable credentials for a temporary board and game. In another terminal at the same directory run `node experiments/channels/independent.mjs` with Node.js 26. Paste the JSON after `RESULT` and send EOF (Control-D on macOS). Expect a PASS line for the HTTP read, board move and zone crossing. Type `stop` in the first terminal to delete the local data.

The following steps implement the same exchange in any language with HTTP, JSON and [WebSocket](/docs/glossary#websocket) support. Use a fresh server. Replace PORT, READER and WRITER with the printed values.

## Read and move a card {#board}

1. Fetch `GET http://127.0.0.1:PORT/board` with the header `Authorization: Bearer READER`. Expect 200 and a board with a numeric `version` and `cards` in ID order. Each card has an integer `id`, opaque revision string `rev`, `lane` and `title`. Invalid credentials get 403.
2. Open `ws://127.0.0.1:PORT/v1`. The path selects protocol version 1. Unknown paths get HTTP 404. Send each line below as a separate UTF-8 JSON text message when ready.
3. Send the join. Wait for a reply with `id` 1, `ok` true and the full board in `state`. Replace the preview. The server subscribed before reading, so a concurrent commit can trigger another view. A second client can join with READER to watch.
4. Copy the current revision of card 1 into CURRENT_REV and send the move. Use a different lane from the current one, choosing from `todo`, `doing` and `done`. Expect `{"id":2,"ok":true}` after commit.

@snippet channels_board "Client · one message at a time"

All authorized subscribers, including the writer, can receive a separate update with `topic`, `seq` and `state`. Apply the state, then send the last line using the actual `seq` you received. This grants permission for one more update. There is no reply to `seen`. A stale number has no effect. The join reply precedes updates. Handle a command reply and its update in either order.

While a client is busy, several changes can become one current view. Intermediate versions can disappear. The example also accepts `"patch":true` on board join. Apply `changed` cards by ID only when `base` matches your current version. Advance to `version`. Rejoin for full state on a mismatch.

## Change topics and play {#game}

Send leave and wait for `{"id":3,"ok":true}`. Discard any old view. Join the game and wait for success before stepping east.

@snippet channels_world "Client · one message at a time"

The server assigns a boat to this membership. Its view contains `player`, zone `z`, position `x` and `y`, revision `rev`, population `count` and `cells`. Each cell is an array of x, y and boat count. Sixteen zones form a four-by-four grid with coordinates 0 through 7 in each. Moving east from the right edge gives `{"id":5,"ok":true,"z":1,"x":0,"y":0}`. The map wraps in all four directions. Use lowercase `north`, `east`, `south` and `west`. Only players in affected zones receive refreshed views. Acknowledge them just like the board.

## Share a connection {#slots}

To play while watching the board, open a fresh socket and name two memberships. Include each name in every corresponding message, including `seen` and leave. The server echoes it.

@snippet channels_slots "Client · two memberships"

Each slot (1–32 UTF-8 bytes) has its own command order and one outstanding update. Omitting the slot selects the default membership. Up to eight memberships share one authenticated identity, even after leave. Every join requires a credential. Changing identities requires a new connection.

Use positive integer request IDs through 9007199254740991, unique while outstanding in that slot. Match replies by slot and ID. Sequence numbers increase across the socket, so gaps in a slot are normal. Commands in different slots may finish in either order. The socket still shares its transport capacity.

## Errors and recovery {#recovery}

- A stale revision gets `{"id":2,"ok":false,"error":"conflict"}`. Inspect fresh state. Expect `forbidden` for denied operations, `invalid` for malformed commands and `unavailable` at capacity. Wait before rejoining or retrying a rejected read. Allow eight outstanding commands per slot and 16 pending requests across the socket, including joins.
- A failed named membership sends a message such as `{"slot":"tasks","ended":true}`. Discard its outstanding work. A failed default membership closes the connection (1011). A request times out after five seconds. Reconnect with increasing randomized delays, authenticate again and replace local state from a fresh join. A game rejoin creates a new boat.
- A missing reply leaves a write uncertain, including after leave. In the lab, replace `move` with `lose` to disconnect after commit. Rejoin and inspect the card before deciding what to do. Never automatically repeat a mutation. Reusing an ID can execute twice. To prove who committed, store an operation receipt with the write.
- Binary frames close with 1003, malformed JSON or duplicate keys with 1007 and input over 4,096 bytes with 1009 or a reset. Invalid output or a message over 65,536 bytes ends its named membership or closes the default connection (1011).
- After three forbidden joins, another attempt closes the socket with 1008. A socket also allows at most 16 authentication attempts in any ten seconds, including successful joins. Limit new connections per client at your proxy and rate-limit identity checks across sockets.
- Other policy failures (1008) include no successful join within ten seconds, invalid or duplicate outstanding IDs, more than 256 text messages per server second, revoked access and missing `seen` for 15 seconds. Respond to pings every 25 seconds. The idle limit is 60 seconds.

## Move a card over HTTP and watch it live {#tutorial}

One editor will move a card from `todo` to `doing`. A signed-in browser will show the change without polling. A second copy of the HTTP request will recover the same receipt. Use the 0.14.0 checkout for this walkthrough.

**Start with the generated routes.** In a new app with a matching CLI and runtime, run `bin/zev add channels`, `bin/zev g channel updates`, `bin/zev g api messages` and `bin/zev test`. Expect passing tests for both handlers. POST a JSON object with `"message":"hello"` to `/api/messages` to get a byte count of 5. An empty object returns HTTP 422 with `fields.message` set to `expected_text`. The native socket at `/socket/updates` denies joins until you implement authentication and authorization. Use the [CLI reference](/docs/cli#generate-channel) for custom paths.

**Run the finished board.** The checkout includes the handlers, database, sessions and tests in `examples/board`. From the repository root with OTP 28, rebar3, a C compiler, Deno and OpenSSL installed, run the following commands. The test creates a disposable account, SQLite database and local HTTPS listener, then removes them. Look for the HTTP move test in both Chromium and WebKit.

@snippet channels_verify "Terminal · repository root" terminal

**Follow the browser.** Put an `<output id="column"></output>` on the board page. The fixture signs in by sending its disposable token as the body of a same-origin POST to `/login`. The server issues a secure session cookie. Call `const board = await watchBoard()` after login and `board.stop()` when leaving. The first snapshot supplies the current column, even if the card changed after GET `/board`. The short demo disables reconnects so a broken connection is visible in the test.

@snippet channels_watch "Browser · board page"

In `board_routes:compile/1`, the socket checks the browser origin and loads the session before `zev_api:require_session/1` resolves the editor. The socket receives the principal, including a revocation check. `authorize/3` runs again for a command or view. Keep browser write routes behind CSRF protection. This example uses exact origin checks on login and logout.

**Send a command from a second client.** Use the trusted HTTPS origin as `base` and the native editor's token as `token`. The test uses a private loopback connection to the backend. Wait for the first snapshot, then save `const command = {key: crypto.randomUUID(), revision: 0, column: 'doing'}` for this fresh board. Call `await moveCard(base, token, command)`. In an existing board use the current revision from a bearer GET to `/api/board`.

@snippet channels_move "Native JavaScript client · move a card"

Expect `result` to be `applied`, the revision to reach 1 and the browser to display `doing`. The API checks the bearer token with the same verifier as a native socket join. Both transports share the internal `command/2` function in `board_routes`. The store locks the card, checks the grant, writes the card and the receipt together, then wakes subscribers after commit.

**Recover a lost reply.** Repeat the call with the same editor, key and input. Expect `replayed` and revision 1. A timeout leaves the outcome unknown. Keep the command and check the receipt before deciding to retry. Changing the input under that key returns 409 `key_reused`. A fresh key with stale revision 0 returns 409 `conflict`. Read the latest board before starting another move. The restart tests drop the original reply, restart the service and reconcile the receipt.

**Choose JSON errors.** Use `error_handler => fun zev_api:framework_error/1` and `early_errors => json` in the app config. Choose `errors => json` for session, CSRF and Supabase guards. Send explicit application errors with `zev_api:failure/2` or `zev_api:invalid/1`. Keep codes and field names public. Clients can use `error`, optional `fields` and the diagnostic `error_id` without parsing prose. A failed bearer check returns 401 with a Bearer challenge. A provider outage returns 503.

## Connect your application {#server}

From the checkout root run `examples/channels/verify` to test [two isolated consumers](https://github.com/hegyessy/zev/tree/main/examples/channels). For a known recipient, an ordinary Erlang send is enough. Use `zev_events` for local wakeups. Use `zev_channels` when each reader needs authorization, command replies and paced updates. Start the application and implement `authorize/3`, `init/3`, `view/1` and `handle_request/2`. Publish after committing. See `h(zev_channels).` in the compiled Erlang shell for the message shapes.

Budget one subscriber per membership with `topics`, up to eight per socket. Add one for each Live stream and one for each subscribing component or other direct reader. A listener connection limit alone cannot size this pool. With the default 1,024 slots, channel workers can use 768 and each identity can use 32 across all connections on that node. The other 256 remain available to direct subscribers, including Live. Allow extra room for components.

Set `max_subscribers`, `max_channel_subscribers` and `max_subscribers_per_identity` on `zev_channels` before startup. The channel default is three quarters of the total. The identity default is half the channel budget up to 32. Both round down with a minimum of one. Use a stable account identity across connections and token renewals. Different identities have separate limits.

An invalid limit reports the option name and either `expected_positive_integer` or `{exceeds, ParentKey}`. A subscription that times out after five seconds returns `{error, unavailable}`. Back off before retrying. The notifier cancels that attempt before handling a retry from the same process. A notification already in flight can still arrive. Always read the current selection when notified.

A callback that raises an exception, or returns a value of the wrong shape, ends the membership. A join in progress fails with `unavailable`, the same answer as a full subscriber pool. Read the server log to tell them apart. Only a callback failure writes an error there, such as `Channel callback board_channel:handle_request/2 raised (error), so the membership ended. The command may already have committed.` The log names the callback and the kind of exception only. It leaves out the reason and the arguments because they can hold credentials or user data. Catch and log the cause inside your own callback when you need it. Return `{error, invalid, State}` from `handle_request/2` for a command you do not recognize, so that a mistyped message does not end the membership.

`init/3` returns its options as a map with the keys `topics`, `window` and `signal`. A misspelled key such as `topic`, or a value of the wrong shape, fails the join with `unavailable`. The log names the key: `Channel callback board_channel:init/3 returned invalid options, so the join failed with unavailable: unknown keys [topic].`

`zev_channels:request/3` tells you whether a command ran. `{error, forbidden}` means `authorize/3` refused it and `handle_request/2` did not run. `{error, revoked}` means the caller lost view access and the membership ended before the reply. The command may have committed, for example when it removed the caller's own access. `{error, unavailable}` and `{error, timeout}` leave the write uncertain in the same way. After any of these three, join again and read fresh state before another write. A WebSocket client sees the revoked case as close code 1008 without a reply.

Add `zev_websocket` to serve other languages. Implement `authenticate/1` in the same module, here `board_channel`, and mount the adapter at `/v1` with this entry in your Cowboy route table:

`{"/v1", zev_websocket, zev_websocket:options(#{handler => board_channel})}`

`zev_websocket:options/1` checks the route once, when your application builds its route table. A mistake stops startup with an error that names the option, such as `{invalid_option, websocket, handler, required}` for a missing handler. It also rejects a handler module that lacks one of the five callbacks, an `origins` value that is not a list of binaries, and keys it does not know. A route written without `options/1` gets the same check on every connection attempt instead: the client receives HTTP 500 and the log shows the same error, without the request's headers.

Keep identity and access checks fast. Recheck permissions where you commit writes. The lab uses temporary role tokens on loopback. Use TLS, finite send timeouts and individual credentials in deployment. Native clients may omit Origin. Browser origins get 403 unless you explicitly allow their exact origins, for example with `origins => [~"https://board.example"]` beside `handler`. Origin checks alone cannot identify a user.

If the identity database is down, the client sees a different result depending on which check failed.

- If `authenticate/1` raises, the join returns `forbidden`, just as it does for a wrong credential.
- If the channel worker's `authorize/3` raises during the join, the join returns `unavailable`. An explicit refusal still returns `forbidden`.
- If the socket's own `authorize/3` check raises before delivery or on a heartbeat, the socket closes with code 1008.

The server logs one error for each failure, such as `WebSocket callback board_channel:authenticate/1 raised (error) and the client was refused.` The log names the callback and the kind of exception only. It leaves out the reason because that can hold the token. Catch and log the cause inside your own callback when you need it.

To group refreshes across readers, use [mailbox grouping](/docs/live-components#shared) where the application saves changes. To group signals at one membership, return `window => mailbox` in the options from `init/3`. The default is zero, which handles each signal immediately.

## Share a snapshot with the right readers {#snapshots}

At a support desk, every agent in East sees the same tickets. A customer sees only their account's tickets and public replies. If many readers ask for the same view, the process that saves tickets can build that view once and share it in [ETS](/docs/glossary#ets), Erlang's in-memory tables.

Try one ticket in a fresh OTP 28 shell. Run `erl` in any directory and paste this block. Expect ticket 7 and its reply, with no private note.

@snippet channels_snapshots "Erlang shell · read account 42's view"

In your app, create the table once in the ticket owner's `init/1` and give readers its identifier, `Desk`. After a commit, select each audience's tickets and fields. Replace all affected views together with one `ets:insert/2`, then [notify readers](/docs/live-components#shared). Each lookup gets a version and its tickets together. For a private note, update only the agent view and its version. Wake only the agents.

Choose the key from server permissions. A protected table lets only its owner write, but any process on the same Erlang node can read it. If a view is missing, ask the owner for that audience's view. If the owner exits, its table disappears. End the membership and rejoin after recovery. Exit the shell with `q().`

Start with reads from the owner. Measure writer reply time before adding a cache. Building views on every write can delay replies even when nobody is watching.

## Recheck access when permissions change {#grants}

An agent can lose access while a command or an update waits. The [support desk example](https://github.com/hegyessy/zev/tree/main/experiments/cluster) keeps a [grant](/docs/glossary#grant) for each user. It stores `{Id, Scope, make_ref()}` when assigning access. Here `Scope` is the key for the permitted view, such as `{east, agent}`. The reference distinguishes two assignments of the same role. On each join, `authenticate/1` verifies the token and returns the current grant as the identity.

@snippet channels_grants "experiments/cluster/cluster_desk_channel.erl · membership callbacks"

The desk compares the whole grant with its current record. Only an agent may issue commands. Check again in the ticket owner immediately before writing. The channel calls `authorize/3` with `view` after building a view and before forwarding a command reply. The WebSocket adapter checks again before delivery. These checks also work when every read goes directly to the owner.

On downgrade or restoration, replace the grant with a fresh reference. On revocation, delete it. Immediately publish `{grant, Id}` separately from grouped ticket changes. A membership's `window` covers all its topics, including grant changes. The desk leaves it at zero and groups only ticket updates in the owner so an idle reader gets a prompt access check.

The old membership fails its next check even if the role was restored. Reconnect for the new identity. A stalled connection may stay open until its next check or timeout. Revocation cannot recall data already sent.

## Measure local delivery {#metrics}

Use `zev_metrics:attach/0`, `snapshot/0` and `detach/0` in a dedicated local observer. Measure a read with `zev_metrics:read/1`. Compare counts before and after the operation. A WebSocket byte count measures data handed to the transport. Verify the reader's revision separately.

Notifier and admission reports omit identities and topics from formatted state and event logs. Explicit OTP debugging can still record raw messages and state outside the formatter. The notifier suppresses tracing and mailbox inspection. Restrict shell access and keep raw debug output, stack traces and crash reports private.

## Share changes between servers {#peers}

`zev_events:publish/1` wakes local subscribers. On connected Erlang nodes that run the same OTP `pg` scope, membership metadata still travels between nodes. Peers can see topic terms and subscriber PIDs. Use opaque identifiers and keep credentials out of topics. The notifier's subscriber limits, counters and pending wakeups are local to each node.

Suppose Ana updates an agenda on one server while Ben reads it on another. After saving the change, mark the agenda topic in `zev_relay`. Send the pending topics to Ben's server so it can read the latest agenda. If Ana makes ten more edits before the reply, the relay remembers one more refresh. Use a separate reconciliation check if a missed refresh matters.

To show who's in the meeting, give each connection a place in `zev_tracker`. Two tabs get different keys even when both belong to Ana. Send an initial list, then just the changes. During quiet periods send a small renewal. Ben's server holds a `zev_replica` for Ana's server. It asks for a fresh list after a missed change and hides remote attendees when their lease expires. A lease is the time the receiver will trust the last update.

Try the [three examples](https://github.com/hegyessy/zev/tree/main/examples/peers) from the checkout root with OTP 28 and rebar3. Run `examples/peers/verify` and expect three passing tests. The first project uses only the relay, the second uses only the tracker and the third sends both kinds of updates over one link.

Both packages work without Channels or a web server. Your application owns peer authentication, the connection, timeouts and access checks. Give a restarted tracker a higher boot number so an old message cannot overwrite the new list. Keep authoritative writes in your data store and use presence only for display.
