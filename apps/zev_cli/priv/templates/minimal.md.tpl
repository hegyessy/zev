# @@APP@@

From this folder, run `bin/zev server` and open
[the home page](http://127.0.0.1:8080/). The first run needs Erlang/OTP 28
or newer, rebar3 and a network connection.
Edit `priv/views/home.mustache` and save to see the browser refresh.
Type `q().` in the Erlang shell to stop the server.

## Add a page

Create `priv/views/about.mustache` with `<h1>About</h1>`.
Add this line at the start of the list in `routes/0` in `src/@@APP@@.erl`.

```erlang
zev:get(~"/about", ~"about"),
```

Open [the new page](http://127.0.0.1:8080/about). It shares
`priv/views/layouts/site.mustache` with the home page and
`priv/views/404.mustache`. Use `bin/zev test` to check the home page and
the response for a missing address.
