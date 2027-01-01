-module(zev_sqlite_schema).
-moduledoc false.
-compile(warn_missing_doc).
-export([plan/2, drift/2, migrate/2]).

-doc false.
plan(Db, Schemas) -> transaction(Db, "BEGIN", fun zev_sqlite_dialect:plan/2, Schemas).

-doc false.
drift(Db, Schemas) -> transaction(Db, "BEGIN", fun zev_sqlite_dialect:drift/2, Schemas).

-doc false.
migrate(Db, Schemas) -> transaction(Db, "BEGIN IMMEDIATE", fun zev_sqlite_dialect:migrate/2, Schemas).

transaction(Db, Begin, Fun, Schemas) ->
    try
        [] = query(Db, Begin, []),
        try
            Result = Fun(fun(Sql, Args) -> query(Db, Sql, Args) end, Schemas),
            [] = query(Db, "COMMIT", []),
            Result
        catch Class:Error:Stack ->
            %% Some SQLite errors already end the transaction. Never return a
            %% connection with an open transaction after a failed migration.
            case esqlite3:get_autocommit(Db) of
                true -> ok;
                false -> ok = esqlite3:exec(Db, "ROLLBACK")
            end,
            erlang:raise(Class, Error, Stack)
        end
    catch throw:{schema, Reason} -> {error, Reason}
    end.

query(Db, Sql, Args) ->
    case zev_sqlite:query(Db, iolist_to_binary(Sql), Args) of
        {error, Code} when Code band 255 =:= 5; Code band 255 =:= 6 -> refuse(busy);
        {error, Code} -> refuse({sqlite, Code});
        Rows -> Rows
    end.

refuse(Reason) -> throw({schema, Reason}).
