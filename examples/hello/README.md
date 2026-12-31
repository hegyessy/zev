# Hello

The smallest example: one GET route returns `Hello from Erlang!` without
templates or a database. See [the application](src/zev_hello.erl).

With Erlang/OTP 28+ and rebar3 installed, run from the framework repository root:

```sh
rebar3 shell --apps zev_hello
```

Open the printed URL, normally `http://localhost:8080/`. Stop with `q().`.
This uses the current framework checkout and its shared build. It has no data setup.

For a standalone project, follow [Your first page](http://localhost:8080/docs/getting-started)
on the [documentation website](../../docs/site/README.md).
