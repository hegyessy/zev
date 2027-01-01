# Examples

[Board](board/README.md) recovers a signed-in socket and a committed move after a server crash.

[Metrics](metrics/README.md) separates a slow data read from a slow subscriber in a standalone OTP app and a Live board.

[Peers](peers/README.md) tests board notifications, expiring attendance and a meeting that combines both libraries.

[Channels](channels/README.md) checks an Erlang consumer and a Node.js client against separate, temporary applications.

The [Hello app](hello/README.md) is a small verification app built with the
current framework checkout. It has one route and no data or deployment setup.
From the repository root, run `rebar3 shell --apps zev_hello` and open the
printed address.

The [documentation site](../docs/site/README.md) teaches complete workflows.
Its displayed code is also used by tests that assemble disposable applications.
The distribution check creates a fresh standalone app and verifies published
packages without maintaining another example app in this repository.

For HTML authored as Erlang, follow the HTML guide at
`/docs/html` on the [local documentation site](../docs/site/README.md).
It shows optional `zev_html` setup and a page built with Erlang HTML macros.
The linked Fieldnotes chapter uses those macros in a live greeting; the
independent live member editor shows a complete Erlang HTML document.
