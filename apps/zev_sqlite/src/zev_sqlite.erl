-module(zev_sqlite).
-moduledoc """
SQLite storage for `zev_store`. Pass a Unicode filename or `":memory:"`.

Each store owns one connection with foreign keys enabled. Transactions acquire
the write lock up front. A competing connection waits up to 500 ms for a lock
before reporting `{error, busy}`. Writes are never replayed.

Dates use YYYY-MM-DD text and UTC timestamps use YYYY-MM-DDTHH:MM:SSZ.
Booleans use integers 0 and 1. Updates and deletes match both the primary
key and the revision in the writing statement.
""".
-behaviour(zev_store_adapter).
-compile(warn_missing_doc).
-export([open/1, close/1, plan/2, drift/2, migrate/2, begin_tx/1, begin_snapshot/1, commit/1, rollback/1,
         supports_scope/0, execute/4, select_sql/3, encode/1, maintenance/4]).

-doc false.
supports_scope() -> true.

-doc false.
open(File) ->
    %% The driver takes a byte list for SQLite's NUL-terminated UTF-8 path.
    try unicode:characters_to_binary(File) of
        Bin when is_binary(Bin), byte_size(Bin) > 0 ->
            case binary:match(Bin, <<0>>) of
                nomatch -> connect(binary_to_list(Bin));
                _ -> {error, invalid_filename}
            end;
        _ -> {error, invalid_filename}
    catch
        error:badarg -> {error, invalid_filename}
    end.

connect(Path) ->
    case esqlite3:open(Path) of
        {ok, Db} ->
            maybe
                ok ?= esqlite3:exec(Db, "PRAGMA busy_timeout=500; PRAGMA foreign_keys=ON"),
                [[1]] ?= esqlite3:q(Db, "PRAGMA foreign_keys"),
                {ok, Db}
            else
                _ -> close(Db), {error, unavailable}
            end;
        {error, _} -> {error, unavailable}
    end.

-doc false.
close(Db) -> esqlite3:close(Db).

-doc false.
plan(Db, Schemas) -> zev_sqlite_schema:plan(Db, Schemas).

-doc false.
drift(Db, Schemas) -> zev_sqlite_schema:drift(Db, Schemas).

-doc false.
migrate(Db, Schemas) -> zev_sqlite_schema:migrate(Db, Schemas).

-doc false.
begin_tx(Db) -> command(Db, "BEGIN IMMEDIATE").

-doc false.
begin_snapshot(Db) -> command(Db, "BEGIN DEFERRED").

-doc false.
commit(Db) -> command(Db, "COMMIT").

-doc false.
rollback(Db) -> command(Db, "ROLLBACK").

command(Db, SQL) ->
    case esqlite3:exec(Db, SQL) of
        ok -> ok;
        {error, Code} -> failure(Code)
    end.

-doc false.
select_sql(Db, SQL, Params) ->
    zev_sql:savepoint(fun(Q) -> command(Db, Q) end,
                      fun() -> report(Db, SQL, Params) end).

report(Db, SQL, Params) ->
    case esqlite3:prepare(Db, SQL) of
        {ok, Stmt} ->
            try
                case bind(Stmt, Params) of
                    ok -> report_rows(Db, esqlite3:fetchall(Stmt));
                    _ -> {error, invalid_parameters}
                end
            after esqlite3:reset(Stmt) end;
        Error -> report_rows(Db, Error)
    end.

%% SQLite numbers slots by first appearance, so bind $2 by name even
%% when it precedes $1. An omitted binding would silently become NULL.
bind(Stmt, Params) ->
    case esqlite3:bind_null(Stmt, length(Params) + 1) of
        {error, 25} ->  % SQLITE_RANGE, no extra slot
            esqlite3:bind(Stmt, [{[$$ | integer_to_list(I)], encode(V)}
                                 || {I, V} <- lists:enumerate(Params)]);
        _ -> {error, invalid_parameters}
    end.

report_rows(_, {error, 20}) -> {error, invalid_parameters};  % SQLITE_MISMATCH
report_rows(Db, {error, Code}) when Code band 255 =:= 1 ->
    #{errmsg := Message} = esqlite3:error_info(Db),
    {error, {sql, Code, Message}};
report_rows(_, {error, Code}) -> failure(Code);
report_rows(_, Rows) ->
    {ok, [list_to_tuple([case V of undefined -> null; _ -> V end || V <- R]) || R <- Rows]}.

-doc false.
execute(Db, Spec, {save_all, Ops}, transaction) ->
    Run = fun(Columns, SQL, Params) -> batch(Db, Columns, SQL, Params) end,
    zev_sql:savepoint(fun(SQL) -> command(Db, SQL) end,
                      fun() -> zev_sql:batch(sqlite, Spec, Ops, Run) end);
execute(Db, Spec, Op, _Mode) ->
    zev_sql:execute(sqlite, Spec, Op, fun(Columns, SQL, Params) ->
        %% esqlite 0.10.1 finalizes the statement but its fetchall loop
        %% does not handle the documented '$busy' result of step/1.
        try esqlite3:q(Db, zev_sql:generated(SQL), [encode(V) || V <- Params]) of
            Result -> rows(Columns, Result)
        catch error:{case_clause, '$busy'} -> {error, busy}
        end
    end).

batch(Db, Columns, SQL, Params) ->
    case esqlite3:prepare(Db, SQL) of
        {error, Code} -> failure(Code);
        {ok, Statement} ->
            Save = fun(Args) -> save(Statement, Columns, Args) end,
            try zev_store_adapter:map_changes(Save, Params)
            after esqlite3:reset(Statement) end
    end.

save(Statement, Columns, Args) ->
    case esqlite3:bind(Statement, [encode(V) || V <- Args]) of
        {error, Code} -> failure(Code);
        ok ->
            %% fetchall resets a completed statement, ready for the next bind.
            case rows(Columns, esqlite3:fetchall(Statement)) of
                {ok, [Row]} -> {ok, Row};
                {ok, []} -> {error, conflict};
                Error -> Error
            end
    end.

rows(_, {error, Code}) -> failure(Code);
rows(Columns, Rows) ->
    try
        {ok, [#{K => decode(T, V) || {K, T} <- Columns && V <- Row} || Row <- Rows]}
    catch
        throw:invalid_row -> {error, invalid_row}
    end.

-doc false.
encode(true) -> 1;
encode(false) -> 0;
encode(Value) when is_tuple(Value) -> zev_iso8601:format(Value);
encode(Value) -> Value.

decode(_, undefined) -> null;
decode(boolean, 1) -> true;
decode(boolean, 0) -> false;
decode(integer, N) when is_integer(N) -> N;
decode(text, Text) when is_binary(Text) ->
    case zev_model:valid(text, Text) of
        true -> Text;
        false -> throw(invalid_row)
    end;
decode(Type, Text) when Type =:= date; Type =:= timestamp ->
    case zev_iso8601:parse(Type, Text) of
        {ok, Value} -> Value;
        error -> throw(invalid_row)
    end;
decode(_, _) -> throw(invalid_row).

%% SQLite implements ON DELETE RESTRICT via a trigger (1811). Missing targets
%% during insert and update give the ordinary foreign key code (787).
failure(2067) -> {error, unique};
failure(787) -> {error, reference};
failure(1811) -> {error, reference};
failure(Code) when Code band 255 =:= 5; Code band 255 =:= 6 -> {error, busy};
failure(_) -> {error, unavailable}.

-doc false.
maintenance(backup, File, Schemas, #{backup := Folder}) ->
    zev_sqlite_backup:copy(File, Folder, Schemas);
maintenance(restore, _, Schemas, #{backup := Folder, into := Into}) ->
    zev_sqlite_backup:copy(filename:join(Folder, "database.sqlite3"), Into, Schemas).
