# Use the @@NAME@@ resource

From your application directory, with the server stopped, run

```sh
bin/zev build
bin/zev db status --offline
bin/zev db setup --offline
bin/zev test
bin/zev server
```

Review the plan before setup. Expect a new `@@NAME@@` table on first use.
Generation and server startup never migrate the database. Open
`http://127.0.0.1:8080@@PATH@@`, create a record and open its edit page
in two tabs. Save the first edit and submit the second. The second tab
keeps its draft and points to the latest record. Stop the server with
`q().` and restart it. The first edit should still be there.

## Make the resource your own

- In `src/@@MODEL@@.erl`, declare columns in `schema/0`. Export `validate/1`
  for application rules. It receives all proposed fields after type checks.
  Return an empty map on success or a map of field names to error atoms.
- In `src/@@PAGE@@.erl`, `bind/2` chooses the editable fields. Omitted
  values retain their defaults or previous values. Blank text stays empty
  text. Blank nullable integers and booleans become `null`. Customize
  messages in `priv/views/@@NAME@@/fields.mustache`.
- In `src/@@PATHS@@.erl`, change `collection/0` once to move links,
  redirects and routes. Pass the saved integer ID to `show/1` and `edit/1`.
  Run `bin/zev routes` to check the new paths.
- Each list page shows up to 100 records in ID order. Next keeps the
  current filter. With `--search`, matching is a case-sensitive substring.
  Only `--with-delete` registers a deletion endpoint.
- Browser middleware checks session and CSRF tokens. Add your own access
  checks before exposing private data. A revision detects a concurrent
  edit and grants no permissions.

## Database and release

`src/@@APP@@_db.erl` lists the models and sets the SQLite file. Development
defaults to `data/development.sqlite3`. `@@APP@@:children/0` supervises the
pool. `@@APP@@_db:assign/2` lends a store for one request.

For deployment, build with `bin/zev release`. Set `ZEV_DATABASE` to an
absolute file path on persistent storage and `APP_ORIGIN` to your public
HTTPS origin. Use the same environment for the offline commands and the
running release. For example, with the release stopped and a matching
installed CLI, run

```sh
export ZEV_DATABASE=/absolute/path/@@APP@@.sqlite3
export APP_ORIGIN=https://app.example.com
zev db status --release _build/prod/rel/@@APP@@/bin/@@APP@@ --offline
zev db setup --release _build/prod/rel/@@APP@@/bin/@@APP@@ --offline
```

The generated memory sessions expire on restart.

## Manual options

- With `--manual-setup`, add `zev_store`, `zev_session`, `zev_csrf` and
  your adapter (`zev_sqlite` by default) to `rebar.config` and the runtime
  applications in `src/@@APP@@.app.src`. Match the existing Ze'ev URL and
  revision. Set `sessions => #{store => memory, origin => development}`
  in `@@APP@@:config/0` for local use. Ignore `data/` in Git.
- With `--manual-database`, register `@@MODEL@@` in your existing model
  list. Supply the store as `Ctx#{store => Store}` in `@@APP@@_db:assign/2`.
  Follow your backend's setup and migration process.
- With `--no-route`, add `@@PAGE@@:routes()` to a group with
  `zev:browser()`, your access checks and `fun @@APP@@_db:assign/2`.

## Test in isolation

`test/@@PAGE@@_tests.erl` tests this page separately from your application's
route registration and policies. This scope also applies with `--no-route`.
The default browser journey combines `zev_test:with_app/3` with a disposable
SQLite store. With `--manual-database`, supply your own test database for
the browser journey. Always test your own access policy separately.

Here is an independent store test to add to `test/@@MODEL@@_tests.erl`
when using SQLite. Run `bin/zev test` to check that the row survives a read.

```erlang
save_test() ->
    zev_store:temporary([@@MODEL@@], fun(Store) ->
        {ok, Row} = zev_store:create(Store, @@MODEL@@, #{@@EXAMPLE@@}),
        ?assertEqual({ok, Row}, zev_store:get(Store, @@MODEL@@, maps:get(id, Row)))
    end).
```
