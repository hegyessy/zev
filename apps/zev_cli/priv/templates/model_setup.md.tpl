# Use @@MODEL@@

In `src/@@MODEL@@.erl`, `schema/0` declares columns for the `@@NAME@@` table.
The store assigns an integer ID and tracks a revision on every saved row.

From your application directory, run `bin/zev test`. Expect the generated
test in `test/@@MODEL@@_tests.erl` to pass without a database. It previews a
change with `zev_model:change/2`. To apply a business rule, export
`validate/1` in the model. It receives all candidate fields after type
checking. Return an empty map on success or field names mapped to error
atoms.

Generation adds `zev_store` to your dependencies and runtime applications.
With `--manual-setup`, add it to `src/@@APP@@.app.src` and declare it in
`rebar.config` with the same version as your other Ze'ev libraries.

```erlang
{zev_store, "~> @@VERSION@@"}
```

To save records, choose an adapter such as `zev_sqlite`. In an app with
a generated database, add `@@MODEL@@` to `@@APP@@_db:models/0`. With the
server stopped, run `bin/zev build`, review `bin/zev db status --offline`
and apply the plan with `bin/zev db setup --offline`.

Pass a store into your application function. The result includes your
fields directly on the returned map.

```erlang
{ok, Row} = zev_store:create(Store, @@MODEL@@, #{@@EXAMPLE@@}),
{ok, Row} = zev_store:get(Store, @@MODEL@@, maps:get(id, Row)).
```
