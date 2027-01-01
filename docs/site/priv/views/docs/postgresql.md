Use PostgreSQL to share a database between application servers. The same Erlang models, transactions and queries also work with [SQLite](/docs/adapters#sqlite). The connection options and deployment steps are specific to PostgreSQL.

## 1. Prepare the database {#setup}

Use OTP 28 or newer, rebar3 and a PostgreSQL server with [TLS](/docs/glossary#tls) enabled. Have the database administrator create a fresh UTF-8 database called `zev_adapter`, a login called `zev_adapter_app` and a dedicated schema inside that database. A PostgreSQL schema is a namespace for tables.

@snippet postgres_schema "SQL · connected to zev_adapter"

Use a disposable database for this example. Its login owns the schema so it can create tables. For separate migration and runtime permissions, see [the PostgreSQL application](/docs/postgresql-app).

In an empty directory, create `src/` and save the following `rebar.config`. The PostgreSQL adapter brings in the model library and the epgsql driver. Also copy the `{hex, ...}` entry from the `rebar.config` of an app made with `zev new`. It holds the package registry's address and public key.

@snippet postgres_dependencies "rebar.config"

## 2. Configure and supervise connections {#connect}

Add a member model. This example keeps connection settings beside it so you can run the whole example from the shell.

@snippet postgres_store "src/zev_postgres_example.erl"

Set `ZEV_PG_PASSWORD` and `ZEV_PG_CA` in the environment. The latter is the path to the trusted [CA certificate](/docs/glossary#ca). The host must match the server certificate. Set `ZEV_PG_HOST` and `ZEV_PG_PORT` if they differ from `localhost` and `5432`. If `ZEV_PG_DATABASE` or `ZEV_PG_USERNAME` are already set, unset them to use the example database and login. Keep credentials out of source control.

Stop other users of this example database. From the directory with `rebar.config`, run `rebar3 shell --apps zev_postgres`. At the prompt, enter one expression at a time through its final period. The first compiles the model. The second ends in `, ok` to keep the password out of the shell output. Expect `{ok, [{create, members}]}` from `plan/1`. Check that plan before running `migrate/1`.

@snippet postgres_start "Erlang prompt"

Opening connections takes place in the background. Repeat `zev_pool:status(members).` until it shows four idle connections. If it keeps returning `{error, unavailable}`, check the database name, login, certificate and schema permissions. `{error, {driver_unavailable, epgsql}}` means the driver is missing from the build: check the dependency in `rebar.config` and compile again. In an application, put `zev_pool:child_spec(members, Options)` under your supervisor and keep schema changes in a separate offline step.

## 3. Save and query members {#operations}

In the same shell, create Ada and update her email address. The second edit uses the original revision and gets a conflict. The final delete uses the latest revision and returns `ok`.

@snippet postgres_operations "Erlang prompt"

Exit with `q().` to close the pool. For a complete application with separate test and runtime settings, continue to [Private todos in PostgreSQL](/docs/postgresql-app).

## Supported behavior and limits {#limits}

Transactions use PostgreSQL's read committed isolation. Two queries in one transaction can see different committed values. A primary-key lookup in a transaction locks the row for editing. Keep transactions short. When several reads must see the same data, use `zev_store:snapshot/2`.

For TCP, keep `ssl => required` and `{verify, verify_peer}` as shown. The adapter rejects a missing or opportunistic TLS policy before connecting.

The adapter sets a 500 ms lock timeout and a five-second statement timeout. Migrations use both limits. For a long index build, open a dedicated offline connection with `statement_timeout_ms => 120000` beside `connection` and `schema`. This raises the per-statement budget on that connection to two minutes. These apply to database work after you [borrow a connection](/docs/state#limits). A lost reply during commit leaves the result uncertain. Check the saved record before deciding whether to retry. The pool replaces failed connections without replaying writes.

For isolated tests use `zev_store:temporary({zev_postgres, Connection}, Models, Fun)` with a dedicated test database that allows temporary tables. Each callback has its own session. Native SQL can still access other schemas.
