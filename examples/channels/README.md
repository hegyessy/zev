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
