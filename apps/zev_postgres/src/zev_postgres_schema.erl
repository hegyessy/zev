-module(zev_postgres_schema).
-moduledoc false.
-compile(warn_missing_doc).
-export([plan/2, drift/2, migrate/2]).

-define(JOURNAL, ~"""
    CREATE TABLE "_zev_schema" (
        version bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
        table_name text COLLATE "C" NOT NULL,
        declaration text NOT NULL,
        actual text NOT NULL
    )
    """).

-doc false.
plan(C, Schemas) ->
    transaction(C, "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY", fun() ->
        {Steps, _, _} = changes(C, Schemas),
        {ok, Steps}
    end).

-doc false.
drift(C, Schemas) ->
    transaction(C, "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY", fun() ->
        Catalog = catalog(C, [T || _ := #{table := T} <- Schemas]),
        Known = journal(C, Catalog),
        Compare = fun(T, {_, Last}) ->
            case maps:get(name(T), Catalog, missing) of
                missing -> [missing_table];
                {_, Current, _} ->
                    case zev_drift:unchanged(Last, Current) of
                        true -> [];
                        false -> zev_drift:postgres(Last, Current)
                    end
            end
        end,
        zev_drift:report(Schemas, Known, Compare)
    end).

-doc false.
migrate(C, Schemas) ->
    transaction(C, "BEGIN ISOLATION LEVEL READ COMMITTED", fun() ->
        %% Serialize even the first install, when there is no journal to lock.
        query(C, "SELECT pg_advisory_xact_lock(hashtext(current_schema()), 0)", []),
        {Steps, Tables, Install} = changes(C, Schemas),
        apply_steps(C, Steps, Tables, Install)
    end).

transaction(C, Begin, Fun) ->
    try
        command(C, Begin),
        try
            Result = Fun(),
            command(C, "COMMIT"),
            Result
        catch Class:Error:Stack ->
            command(C, "ROLLBACK"),
            erlang:raise(Class, Error, Stack)
        end
    catch throw:{schema, Reason} -> {error, Reason}
    end.

changes(C, Schemas) ->
    Tables = #{Table => maps:map(fun(K, D) -> column(C, K, D, Schemas) end, Fields)
        || _ := #{table := Table, fields := Fields} <- Schemas},
    Names = lists:sort(maps:keys(Tables)),
    %% PostgreSQL implicitly searches pg_catalog before the application schema.
    [refuse({reserved_table, T}) || T <- Names, <<"pg_", _/binary>> <- [name(T)]],
    Catalog = catalog(C, Names),
    Known = journal(C, Catalog),
    case maps:keys(Known) -- [name(T) || T <- Names] of
        [] -> ok;
        [Missing | _] -> refuse({removed_table, Missing})
    end,
    Steps = lists:flatmap(fun(T) ->
        case {maps:get(name(T), Known, missing), maps:get(name(T), Catalog, missing)} of
            {missing, missing} -> [{create, T}];
            {missing, _} -> refuse({unmanaged_table, T});
            {{Decl, Last}, {[~"id", ~"revision" | Keys], Current, _}} ->
                case zev_drift:unchanged(Last, Current) of
                    true -> additions(T, maps:get(T, Tables), Keys, Decl);
                    false -> refuse({schema_drift, T})
                end;
            _ -> refuse({schema_drift, T})
        end
    end, Names),
    Installed = #{T => Indexes || T := {_, _, Indexes} <- Catalog},
    {Steps ++ zev_index:plan(Schemas, Installed), Tables, not is_map_key(~"_zev_schema", Catalog)}.

additions(T, Columns, Keys, Decl) ->
    Existing = maps:filter(fun(K, _) -> lists:member(name(K), Keys) end, Columns),
    case Keys -- [name(K) || K <- maps:keys(Existing)] of
        [] -> ok;
        [Missing | _] -> refuse({removed_field, T, Missing})
    end,
    Proposed = declaration(Existing),
    Proposed =:= Decl orelse refuse(zev_drift:incompatible(postgres, T, Decl, Proposed)),
    [case maps:get(K, Columns) of
        {_, true} -> {add, T, K};
        _ -> refuse({unsafe_addition, T, K})
     end || K <- lists:sort(maps:keys(Columns) -- maps:keys(Existing))].

apply_steps(_, [], _, _) -> ok;
apply_steps(C, Steps, Tables, Install) ->
    case Install of true -> command(C, ?JOURNAL); false -> ok end,
    %% Create all primary keys first. Foreign keys can point forward or form cycles.
    [command(C, ["CREATE TABLE ", ident(T), ~B| ("id" bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, |,
                 ~B|"revision" text COLLATE "C" NOT NULL)|]) || {create, T} <- Steps],
    Updated = lists:usort([element(2, S) || S <- Steps]),
    lists:foreach(fun(T) ->
        Columns = maps:get(T, Tables),
        Keys = case lists:member({create, T}, Steps) of
            true -> lists:sort(maps:keys(Columns));
            false -> [K || {add, Table, K} <- Steps, Table =:= T]
        end,
        Adds = [["ADD COLUMN ", element(1, maps:get(K, Columns))] || K <- Keys],
        case Adds of
            [] -> ok;
            _ -> command(C, ["ALTER TABLE ", ident(T), " ", lists:join(", ", Adds)])
        end
    end, Updated),
    [command(C, zev_index:sql(T, I)) || {index, T, I} <- Steps],
    After = catalog(C, Updated),
    case Install of
        true -> record_table(C, ~"_zev_schema", ?JOURNAL, After);
        false -> ok
    end,
    lists:foreach(fun(T) ->
        record_table(C, name(T), declaration(maps:get(T, Tables)), After)
    end, Updated).

record_table(C, Name, Decl, Catalog) ->
    {_, Actual, _} = maps:get(Name, Catalog),
    query(C, "INSERT INTO _zev_schema (table_name, declaration, actual) VALUES ($1,$2,$3)",
        [Name, Decl, Actual]).

%% PostgreSQL has no canonical CREATE TABLE text. Keep the declaration to
%% compare model changes and a separate catalog snapshot to catch external DDL.
declaration(Columns) ->
    iolist_to_binary(lists:join(", ", [Sql || {_, {Sql, _}} <- lists:sort(maps:to_list(Columns))])).

journal(C, #{~"_zev_schema" :=
                 {[~"version", ~"table_name", ~"declaration", ~"actual"], Shape, []}}) ->
    Tables = #{T => {Decl, Actual} || {T, Decl, Actual} <- query(C, ~"""
        SELECT DISTINCT ON (table_name) table_name, declaration, actual
        FROM _zev_schema ORDER BY table_name, version DESC
        """, [])},
    case maps:take(~"_zev_schema", Tables) of
        {{?JOURNAL, Last}, Rest} ->
            case zev_drift:unchanged(Last, Shape) of
                true -> Rest;
                false -> refuse({schema_drift, '_zev_schema'})
            end;
        _ -> refuse({schema_drift, '_zev_schema'})
    end;
journal(_, #{~"_zev_schema" := _}) -> refuse({schema_drift, '_zev_schema'});
journal(_, _) -> #{}.

catalog(C, Names) ->
    Sql = ~"""
        SELECT c.relname::text,
            ARRAY(SELECT attname::text FROM pg_attribute
                  WHERE attrelid = c.oid AND attnum > 0 AND NOT attisdropped ORDER BY attnum),
            jsonb_build_array(c.relkind, c.relpersistence, c.relrowsecurity,
                ARRAY(SELECT (a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull,
                              a.attidentity, a.attgenerated, col.collname, pg_get_expr(d.adbin, c.oid))
                      FROM pg_attribute a
                      LEFT JOIN pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
                      LEFT JOIN pg_collation col ON col.oid = a.attcollation
                      WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
                      ORDER BY a.attnum),
                ARRAY(SELECT pg_get_constraintdef(oid) FROM pg_constraint
                      WHERE conrelid = c.oid ORDER BY 1),
                ARRAY(SELECT pg_get_indexdef(indexrelid) FROM pg_index
                      WHERE indrelid = c.oid ORDER BY 1),
                EXISTS(SELECT FROM pg_trigger WHERE tgrelid = c.oid AND tgisinternal
                       AND tgenabled NOT IN ('O', 'A')),
                ARRAY(SELECT pg_get_triggerdef(oid) FROM pg_trigger
                      WHERE tgrelid = c.oid AND NOT tgisinternal ORDER BY 1))::text,
            ARRAY(SELECT i.relname::text FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid
                  WHERE x.indrelid = c.oid AND NOT x.indisunique)
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = current_schema() AND c.relname::text = ANY($1::text[])
        """,
    #{N => {Keys, Actual, Indexes} || {N, Keys, Actual, Indexes} <-
        query(C, Sql, [[~"_zev_schema" | [name(T) || T <- Names]]])}.

column(C, K, #{type := Type, required := Required, unique := Unique} = Spec, Schemas) ->
    lists:member(K, [ctid, xmin, xmax, cmin, cmax, tableoid]) andalso refuse({reserved_field, K}),
    Default = case maps:find(default, Spec) of
        error -> [];
        {ok, V} -> [" DEFAULT ", literal(C, V)]
    end,
    Reference = case maps:find(references, Spec) of
        error -> [];
        {ok, Target} ->
            #{table := Other} = maps:get(Target, Schemas),
            [" REFERENCES ", ident(Other), ~B|("id") ON DELETE RESTRICT|]
    end,
    {[ident(K), storage(Type, K), [" NOT NULL" || Required], [" UNIQUE" || Unique],
      Default, Reference], zev_sql:safe_addition(Spec)}.

storage(integer, _) -> " bigint";
storage(text, _) -> ~B| text COLLATE "C"|;
storage(boolean, _) -> " boolean";
storage(date, K) ->
    [" date CHECK (", ident(K), " BETWEEN DATE '0001-01-01' AND DATE '9999-12-31')"];
storage(timestamp, K) ->
    Id = ident(K),
    [" timestamptz CHECK (", Id, " = date_trunc('second', ", Id, ") AND ", Id,
     " BETWEEN TIMESTAMPTZ '0001-01-01 00:00:00+00' AND TIMESTAMPTZ '9999-12-31 23:59:59+00')"].

literal(_, null) -> "NULL";
literal(_, V) when is_boolean(V) -> atom_to_binary(V);
literal(_, V) when is_integer(V) -> integer_to_binary(V);
literal(_, {Y, M, D}) -> io_lib:format("DATE '~4..0B-~2..0B-~2..0B'", [Y, M, D]);
literal(_, {{Y, M, D}, {H, Min, Sec}}) ->
    io_lib:format("TIMESTAMPTZ '~4..0B-~2..0B-~2..0B ~2..0B:~2..0B:~2..0B+00'",
                  [Y, M, D, H, Min, Sec]);
literal(C, Text) ->
    [{Quoted}] = query(C, "SELECT quote_literal($1::text)", [Text]),
    Quoted.

ident(K) -> [$", name(K), $"].
name(K) ->
    N = atom_to_binary(K),
    byte_size(N) =< 63 orelse refuse({identifier_too_long, K}),
    N.

command(C, Sql) ->
    case zev_postgres:command(C, iolist_to_binary(Sql)) of
        ok -> ok;
        {error, Reason} -> refuse(Reason)
    end.

query(C, Sql, Args) ->
    case zev_postgres:query(C, iolist_to_binary(Sql), Args) of
        {ok, Rows} -> Rows;
        {error, Reason} -> refuse(Reason)
    end.

refuse(Reason) -> throw({schema, Reason}).
