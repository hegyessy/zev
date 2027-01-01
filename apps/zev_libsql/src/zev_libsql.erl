-module(zev_libsql).
-moduledoc """
Record storage for one libSQL server using Hrana 3 over HTTP.

    Options = #{url => ~"https://db.example.org", token_env => "DB_TOKEN"},
    {ok, Store} = zev_store:open(zev_libsql, Options, [book]).

Use an HTTPS origin without credentials, a path or query. Plain HTTP is
limited to 127.0.0.1 and localhost names. The optional `token_env` names a
bearer-token environment variable, never a raw token. Cross-origin stream
routing and redirects are rejected. Use a single writable server. Embedded replicas
are unsupported. Turso Cloud has not been verified.

Transactions use `BEGIN IMMEDIATE`. Competing reservations wait up to
`busy_timeout` (default 500 ms, range 1..10000). A timeout waiting for the
reservation returns `busy`. Keep transactions short. The server may roll
back an idle transaction or one that blocks another writer. Lost streams
and ambiguous commits return `unavailable`.
Every statement costs a network round trip. Responses are capped at 10 MiB.

The server must enforce foreign keys. Uniqueness and references use SQLite
constraints. Errors with only the primary `SQLITE_CONSTRAINT` code are classified
by their English diagnostic prefixes. Unknown errors fail closed.
`zev_store:temporary/3` and the CLI backup and restore are not available.
""".
-behaviour(zev_store_adapter).
-compile(warn_missing_doc).
-export([open/1, close/1, plan/2, drift/2, migrate/2, begin_tx/1, begin_snapshot/1,
         commit/1, rollback/1, supports_scope/0, execute/4, select_sql/3]).

-doc false.
open(Options) ->
    maybe
        {ok, Db} ?= zev_libsql_http:open(Options),
        case zev_libsql_hrana:standalone(Db, ~"PRAGMA foreign_keys", []) of
            {ok, [[1]]} ->
                Owner = self(),
                Heir = spawn(fun() -> cleanup(Owner) end),
                ets:setopts(Db, {heir, Heir, rollback}),
                {ok, Db};
            _ -> zev_libsql_http:close(Db), {error, unavailable}
        end
    end.

-doc false.
close(Db) ->
    zev_libsql_hrana:discard(Db),
    Heir = ets:info(Db, heir),
    zev_libsql_http:close(Db),
    Heir ! closed,
    ok.

%% A pool can kill a worker without calling close/1. Its socket dies with
%% it but the remote transaction survives. Inherit the last stream handle
%% privately and close it over a new socket to release the write lock.
cleanup(Owner) ->
    Ref = monitor(process, Owner),
    receive
        {'ETS-TRANSFER', Db, Owner, rollback} ->
            ets:delete(Db, socket),
            zev_libsql_hrana:discard(Db),
            zev_libsql_http:close(Db);
        closed -> ok;
        {'DOWN', Ref, process, Owner, _} -> ok
    end.

-doc false.
begin_tx(Db) -> zev_libsql_hrana:start(Db, ~"BEGIN IMMEDIATE").

-doc false.
begin_snapshot(Db) -> zev_libsql_hrana:start(Db, ~"BEGIN DEFERRED").

-doc false.
commit(Db) -> zev_libsql_hrana:finish(Db, ~"COMMIT").

-doc false.
rollback(Db) -> zev_libsql_hrana:finish(Db, ~"ROLLBACK").

-doc false.
supports_scope() -> true.

-doc false.
plan(Db, Schemas) -> schema(Db, Schemas, fun begin_snapshot/1, fun zev_sqlite_dialect:plan/2).

-doc false.
drift(Db, Schemas) -> schema(Db, Schemas, fun begin_snapshot/1, fun zev_sqlite_dialect:drift/2).

-doc false.
migrate(Db, Schemas) -> schema(Db, Schemas, fun begin_tx/1, fun zev_sqlite_dialect:migrate/2).

schema(Db, Schemas, Begin, Run) ->
    Query = fun(SQL, Args) ->
        case zev_libsql_hrana:query(Db, SQL, Args) of
            {ok, Rows} -> Rows;
            {error, Reason} -> throw({schema, Reason})
        end
    end,
    transaction(Db, Begin, fun() ->
        try Run(Query, Schemas)
        catch
            throw:{schema, Reason} -> {error, Reason};
            error:_ -> {error, unavailable}
        end
    end).

transaction(Db, Begin, Run) ->
    maybe
        ok ?= Begin(Db),
        case Run() of
            {error, _} = Error ->
                zev_libsql_hrana:discard(Db),
                Error;
            Result ->
                maybe ok ?= commit(Db), Result end
        end
    end.

-doc false.
execute(Db, Spec, Op, standalone) when element(1, Op) =/= select, element(1, Op) =/= summary ->
    %% Reserve before sending even a single write. This bounds lock waits
    %% without ever calling a timed-out, possibly applied write retryable.
    transaction(Db, fun begin_tx/1, fun() -> execute(Db, Spec, Op, transaction) end);
execute(Db, Spec, {save_all, Ops}, transaction) ->
    savepoint(Db, fun() ->
        zev_store_adapter:map_changes(fun(Op) -> execute(Db, Spec, Op, transaction) end, Ops)
    end);
execute(Db, Spec, Op, Mode) ->
    zev_sql:execute(libsql, Spec, Op, fun(Columns, SQL, Params) ->
        maybe
            {ok, Rows} ?= zev_libsql_hrana:records(Db, zev_sql:generated(SQL), Params, Mode),
            case lists:all(fun(R) -> length(R) =:= length(Columns) end, Rows) of
                true -> zev_sqlite_dialect:rows(Columns, Rows);
                false -> {error, unavailable}
            end
        end
    end).

-doc false.
select_sql(Db, SQL, Params) ->
    savepoint(Db, fun() ->
        maybe
            {ok, Rows} ?= zev_libsql_hrana:report(Db, SQL, Params),
            {ok, [list_to_tuple(R) || R <- Rows]}
        end
    end).

savepoint(Db, Run) ->
    zev_sql:savepoint(fun(SQL) ->
        case zev_libsql_hrana:query(Db, SQL, []) of
            {ok, []} -> ok;
            _ -> {error, unavailable}
        end
    end, Run).
