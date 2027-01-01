# Board and game fixtures for the v1 WebSocket protocol

See the [protocol guide](../../docs/site/priv/views/docs/channels.md) for the full client contract.

Follow [the startup steps](README.md) to get a port and disposable tokens.
Substitute the printed values for `PORT`, `WRITER` and `READER`. A token
identifies a test role, not an individual user. Never use real credentials.
This protocol is experimental. It listens only on 127.0.0.1 and rejects
upgrades with an Origin header, including browser upgrades.

## Read and move a card

Fetch the initial view with `GET http://127.0.0.1:PORT/board` and an
`Authorization: Bearer READER` header. Expect HTTP 200 and an object with
a numeric `version` and an array of `cards` in ID order. Each card has a
numeric `id`, opaque string `rev`, `lane` and `title`. A missing or invalid
token gets 403.

Open `ws://127.0.0.1:PORT/v1`. An unknown protocol path gets 404.
Send one UTF-8 JSON object in each text message. Use a fresh positive
integer `id` up to 9007199254740991 for each command. It correlates the
reply to that request on this socket. The server retains no replay table.

```json
{"id":1,"op":"join","topic":"board","token":"WRITER"}
```

The reply contains `id: 1`, `ok: true` and the full board as `state`.
The join reply precedes pushes for that membership. Replace the HTTP preview with the join result. Subscribe before reading
on the server so a write during the handoff can still wake the reader.
A second connection can join using READER. To move card 1, copy its
current revision from the join result into the next message.

```json
{"id":2,"op":"move","card":1,"rev":"CURRENT_REV","to":"doing"}
```

The valid destinations are `todo`, `doing` and `done`. For a valid move the writer receives `{"id":2,"ok":true}` after commit.
All subscribers, including the writer, may receive a separate push with
`topic`, a monotonically increasing `seq` on this socket and `state`.
Do not depend on reply and push ordering. The state may cover several
commits. After applying a push with sequence 7, send the following frame.

```json
{"seen":7}
```

This releases one more push. There is no reply to a credit. Old credits
have no effect. The first join must succeed within 10 seconds. The server waits at most 15 seconds for credit. Only the latest
state matters while a client is busy. Intermediate board versions and
positions can disappear. This is unsuitable for replaying individual events.

To try the move-only optimization add `"patch":true` to the board join.
The first reply is always complete. A later push may carry a state such as

```json
{"base":6,"version":7,"changed":[{"id":1,"rev":"NEW_REV","lane":"doing","title":"Mark the northern trail"}]}
```

Apply by ID only if the local version equals `base`. Advance to `version`
and send the credit. Rejoin for a full view on a mismatch. This application
only moves existing cards. Growing the card count triggers a full view.

## Change topics and play

These examples use the default slot. To replace its membership, leave first. Send `{"id":3,"op":"leave"}`
and wait for `{"id":3,"ok":true}`. Discard pending messages for the old
membership. Join World with the same writer identity. To change identity, open a new socket.

```json
{"id":4,"op":"join","topic":"world","token":"WRITER","z":0,"x":7,"y":0}
```

The state identifies your boat as `player`. Its zone, position, local view
revision, population and occupied squares are `z`, `x`, `y`, `rev`, `count`
and `cells`. Each cell is an array of x, y and number of boats, including
your boat. The 16 zones form a four-by-four grid in row order. Coordinates
run from 0 to 7 within each zone. The outer map wraps.

```json
{"id":5,"op":"step","dir":"east"}
```

Expect `{"id":5,"ok":true,"z":1,"x":0,"y":0}`. Only the server chooses
which boat moves. North, east, south and west use lowercase strings.
The map owner groups changes in 25 ms windows, then affected players
receive their current zone view. Use the same credit rule as the board.

## Two memberships

Send `{"slot":"tasks","id":1,"op":"join","topic":"board","token":"WRITER"}`
and use another slot for World on the same socket. Include the slot on
commands, replies, updates and credits, such as `{"slot":"tasks","seen":7}`.
IDs must be unique among outstanding requests per slot. The server orders
commands per membership, with no ordering across slots. Sequence numbers
increase across the whole socket. A named slot can end independently with
`{"slot":"tasks","ended":true}`. Discard its state and rejoin.

## Failures

- Expect `unavailable` if all eight memberships are used or a slot has
  eight outstanding commands or 16 requests are pending across the socket.
  Joins count toward the socket limit. Another authentication attempt after
  three forbidden joins or 16 attempts in ten seconds closes with 1008. An unanswered command times out after five
  seconds. Timeouts end named slots or close the default connection with
  1011. Leaving cancels pending replies. A reply over 65,536 bytes ends
  the named membership or closes the default connection. Missing replies always require reconciliation.

- `{"id":2,"ok":false,"error":"conflict"}` means the card or its revision
  no longer matches. Inspect a fresh view. A denied role gets `forbidden`.
  Malformed commands with a valid ID and same-lane moves get `invalid`.
- The fixture rejects binary commands (1003), invalid JSON (1007), invalid
  IDs, expired credit and revoked access (1008), messages over 4096 bytes
  (1009 or transport reset), and more than 256 incoming text messages in
  a server second (1008). The server pings every 25 seconds.
- A closed socket loses membership. Reconnect, authenticate and join again.
  Use backoff with jitter for a real client. A game join creates a new boat.
  A board restart closes old subscriptions and reloads SQLite.
- Any missing write reply leaves an uncertain result, even on policy closure.
  The test-only `lose` command has the same fields as `move` and closes with
  1011 after commit. Rejoin and read before deciding what to do. A snapshot
  alone cannot prove which writer made a change. Never automatically retry
  a mutation. An application needing that proof must store a command receipt
  atomically with the write.
