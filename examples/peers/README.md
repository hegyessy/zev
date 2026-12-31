# Share a meeting across servers

From the repository root with Erlang/OTP 28 and rebar3 on your path, run

```sh
examples/peers/verify
```

Expect three dependency trees and three passing EUnit tests. The script builds
a temporary project for each example using only the listed packages from this
checkout. It checks their compiled documentation and removes the projects on
exit. The examples pass Erlang terms directly so you can try them without
network listeners, a database or a web application.

1. [Board edits](board_tests.erl) uses `zev_relay` alone. Two edits during a
   pending notification produce a single follow-up request to reread the board.
2. [Attendee expiry](attendees_tests.erl) uses `zev_tracker` alone. A viewer
   forgets Ana after 500 ms of silence. A late renewal requests a fresh roster.
3. [Meeting](meeting_tests.erl) uses both packages. Ana leaves while an
   update is in flight. The next send includes only the roster change.

For real sockets and two Erlang VMs, run the [two-server experiment](../../experiments/cluster/README.md).
