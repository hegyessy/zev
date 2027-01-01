%% The SQLite dialect is shared by the embedded and Hrana adapters.
%% The caller owns the transaction. Query returns rows or throws {schema, Reason}.
-module(zev_sqlite_dialect).
-moduledoc false.
-compile(warn_missing_doc).
-export([plan/2, drift/2, migrate/2, encode/1, rows/2]).

-doc false.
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
decode(_, null) -> null;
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

-define(JOURNAL, ~B|CREATE TABLE "_zev_schema" (version INTEGER PRIMARY KEY, table_name TEXT NOT NULL, ddl TEXT NOT NULL) STRICT|).

-doc false.
plan(Db, Schemas) ->
    {ok, [Step || {Step, _} <- changes(Db, Schemas)]}.

-doc false.
drift(Db, Schemas) ->
    zev_drift:report(Schemas, journal(Db), fun(T, Last) ->
        compare(Db, T, Last, objects(Db, T))
    end).

compare(_, _, _, {[], []}) -> [missing_table];
compare(Db, T, Last, {Indexes, Objects}) ->
    Triggers = [triggers || lists:keymember(~"trigger", 1, Objects)],
    case [DDL || {~"table", DDL} <- Objects] of
        [DDL] ->
            Current = {DDL, Indexes},
            case signature(Current) of
                Last -> Triggers;
                _ ->
                    Names = [N || [N] <- query(Db,
                        "SELECT name FROM pragma_table_xinfo(?) ORDER BY cid", [atom_to_binary(T)])],
                    zev_drift:sqlite(Last, Current, Names) ++ Triggers
            end;
        _ -> [table_definition]
    end.

-doc false.
migrate(Db, Schemas) ->
    %% Plan under the write lock, even when the caller already previewed it.
    Changes = changes(Db, Schemas),
    case Changes =/= [] andalso definition(Db, '_zev_schema') =:= missing of
        true -> query(Db, ?JOURNAL, []);
        false -> ok
    end,
    lists:foreach(fun({Step, Sql}) ->
        query(Db, Sql, []),
        Table = element(2, Step),
        query(Db, "INSERT INTO _zev_schema (table_name, ddl) VALUES (?, ?)",
            [atom_to_binary(Table), signature(definition(Db, Table))])
    end, Changes).

changes(Db, Schemas) ->
    Tables = #{Table => Fields || #{table := Table, fields := Fields} <- maps:values(Schemas)},
    [refuse({reserved_table, T}) || T <- maps:keys(Tables),
                                    <<"sqlite_", _/binary>> <- [atom_to_binary(T)]],
    Known = journal(Db),
    case maps:keys(Known) -- [atom_to_binary(T) || T <- maps:keys(Tables)] of
        [] -> ok;
        [Missing | _] -> refuse({removed_table, Missing})
    end,
    Definitions = maps:map(fun(T, _) -> definition(Db, T) end, Tables),
    Changes = lists:flatmap(fun({Table, Fields}) ->
        Columns = maps:map(fun(Name, Spec) -> column(Db, Name, Spec, Schemas) end, Fields),
        case {maps:get(atom_to_binary(Table), Known, missing), maps:get(Table, Definitions)} of
            {missing, missing} ->
                [{{create, Table}, create(Table, Columns, lists:sort(maps:keys(Fields)))}];
            {missing, _} -> refuse({unmanaged_table, Table});
            {Last, {DDL, _} = Current} ->
                signature(Current) =:= Last orelse refuse({schema_drift, Table}),
                additions(Db, Table, Fields, Columns, DDL);
            _ -> refuse({schema_drift, Table})
        end
    end, lists:sort(maps:to_list(Tables))),
    Installed = #{atom_to_binary(T) => [N || {N, _} <- Indexes]
                  || T := {_, Indexes} <- Definitions},
    Steps = zev_index:plan(Schemas, Installed),
    Changes ++ [{Step, zev_index:sql(T, I)} || {index, T, I} = Step <- Steps].

%% Compare SQLite's actual DDL with the last applied version, then rebuild
%% that version from today's model in physical column order. This avoids
%% parsing SQL or guessing whether a removed field was meant as a rename.
journal(Db) ->
    case definition(Db, '_zev_schema') of
        missing -> #{};
        {?JOURNAL, []} ->
            #{Name => Sql || [Name, Sql] <- query(Db,
                "SELECT table_name, ddl FROM _zev_schema WHERE version IN "
                "(SELECT max(version) FROM _zev_schema GROUP BY table_name)", [])};
        _ -> refuse({schema_drift, '_zev_schema'})
    end.

objects(Db, Table) ->
    Rows = query(Db, "SELECT type, name, sql FROM sqlite_schema "
                     "WHERE tbl_name = ? COLLATE NOCASE AND sql IS NOT NULL "
                     "ORDER BY name", [atom_to_binary(Table)]),
    {[{Name, Sql} || [~"index", Name, Sql] <- Rows],
     [{Kind, Sql} || [Kind, _, Sql] <- Rows, Kind =/= ~"index"]}.

definition(Db, Table) ->
    case objects(Db, Table) of
        {[], []} -> missing;
        {Indexes, [{~"table", Sql}]} -> {Sql, Indexes};
        _ -> refuse({schema_drift, Table})
    end.

%% Old journal entries are just the CREATE TABLE statement. Keep that
%% representation for tables without explicit indexes.
signature({DDL, Indexes}) ->
    iolist_to_binary([DDL, [[";\n", Sql] || {_, Sql} <- Indexes]]).

additions(Db, Table, Fields, Columns, DDL) ->
    Names = #{atom_to_binary(K) => K || K <- maps:keys(Fields)},
    Existing = [case maps:find(Name, Names) of
        {ok, Key} -> Key;
        error -> refuse({removed_field, Table, Name})
    end || [Name] <- query(Db, "SELECT name FROM pragma_table_xinfo(?) WHERE cid > 1 ORDER BY cid",
        [atom_to_binary(Table)])],
    Proposed = create(Table, Columns, Existing),
    Proposed =:= DDL orelse refuse(zev_drift:incompatible(sqlite, Table, DDL, Proposed)),
    [add(Table, K, maps:get(K, Fields), maps:get(K, Columns))
        || K <- lists:sort(maps:keys(Fields) -- Existing)].

create(Table, Columns, Keys) ->
    Definitions = [~B|"id" INTEGER PRIMARY KEY AUTOINCREMENT|, ~B|"revision" TEXT NOT NULL|
        | [maps:get(Key, Columns) || Key <- Keys]],
    iolist_to_binary(["CREATE TABLE ", ident(Table), " (", lists:join(", ", Definitions), ") STRICT"]).

add(Table, K, Spec, Column) ->
    zev_sql:safe_addition(Spec) orelse refuse({unsafe_addition, Table, K}),
    {{add, Table, K}, ["ALTER TABLE ", ident(Table), " ADD COLUMN ", Column]}.

column(Db, Name, #{type := Type, required := Required, unique := Unique} = Spec, Schemas) ->
    Id = ident(Name),
    Default = case maps:find(default, Spec) of
        error -> [];
        {ok, Value} ->
            [[Literal]] = query(Db, "SELECT quote(?)", [encode(Value)]),
            [" DEFAULT ", Literal]
    end,
    Reference = case maps:find(references, Spec) of
        error -> [];
        {ok, Model} ->
            #{table := Target} = maps:get(Model, Schemas),
            [" REFERENCES ", ident(Target), ~B|("id") ON DELETE RESTRICT|]
    end,
    [Id, storage(Type, Id), [" NOT NULL" || Required], [" UNIQUE" || Unique], Default, Reference].

storage(integer, _) -> " INTEGER";
storage(text, _) -> " TEXT";
storage(boolean, Id) -> [" INTEGER CHECK (", Id, " IN (0, 1))"];
storage(date, Id) ->
    [" TEXT CHECK (", Id, " >= '0001-01-01' AND date(", Id, ", '+0 days') IS ", Id, ")"];
storage(timestamp, Id) ->
    %% Normalize first so SQLite's 24:00 and overflowing dates fail the round trip.
    [" TEXT CHECK (", Id, " >= '0001-01-01' AND strftime('%Y-%m-%dT%H:%M:%SZ', ",
     Id, ", '+0 seconds') IS ", Id, ")"].

ident(Name) -> [$", atom_to_binary(Name), $"].

query(Run, Sql, Args) -> Run(iolist_to_binary(Sql), Args).

refuse(Reason) -> throw({schema, Reason}).
