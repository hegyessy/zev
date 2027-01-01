-module(zev_drift_tests).
-include_lib("eunit/include/eunit.hrl").

drift_test_() ->
    Backends = [zev_sqlite] ++ [zev_postgres || zev_pg_test:enabled()] ++
        [zev_libsql || os:getenv("ZEV_TEST_LIBSQL_PORT") =/= false],
    [fun() -> database(A, Test) end
        || A <- Backends, Test <- [fun changed/2, fun pending/2, fun malformed/2, fun unrecognized/2]].

%% The journal snapshot of a table migrated on PostgreSQL 17, and the catalog of
%% the same untouched table after the server moved to 18, which lists each
%% NOT NULL column as a constraint. Both texts were read from real servers.
postgres_server_upgrade_test() ->
    Recorded = snapshot(true, [~"PRIMARY KEY (id)"]),
    Upgraded = snapshot(true, [~"NOT NULL id", ~"NOT NULL name", ~"NOT NULL revision", ~"PRIMARY KEY (id)"]),
    ?assertNotEqual(Recorded, Upgraded),
    ?assert(zev_drift:unchanged(Recorded, Recorded)),
    ?assert(zev_drift:unchanged(Recorded, Upgraded)),
    ?assert(zev_drift:unchanged(Upgraded, Recorded)),
    %% A column that lost NOT NULL differs through the column itself.
    Nullable = snapshot(false, [~"NOT NULL id", ~"NOT NULL revision", ~"PRIMARY KEY (id)"]),
    ?assertNot(zev_drift:unchanged(Recorded, Nullable)),
    ?assertNot(zev_drift:unchanged(Upgraded, Nullable)),
    ?assertEqual([{changed_column, ~"name"}], zev_drift:postgres(Upgraded, Nullable)),
    %% Every other constraint still counts.
    Checked = snapshot(true, [~"CHECK ((name <> ''::text))", ~"NOT NULL id", ~"PRIMARY KEY (id)"]),
    ?assertNot(zev_drift:unchanged(Recorded, Checked)),
    ?assertEqual([constraints], zev_drift:postgres(Recorded, Checked)),
    %% Text that is not a snapshot never counts as unchanged.
    ?assertNot(zev_drift:unchanged(Recorded, ~"[]")),
    ?assertNot(zev_drift:unchanged(~"not json", Recorded)).

snapshot(NameRequired, Rules) ->
    iolist_to_binary(json:encode([~"r", ~"p", false,
        [#{~"f1" => ~"id", ~"f2" => ~"bigint", ~"f3" => true, ~"f4" => ~"a", ~"f5" => ~"", ~"f6" => null, ~"f7" => null},
         #{~"f1" => ~"revision", ~"f2" => ~"text", ~"f3" => true, ~"f4" => ~"", ~"f5" => ~"", ~"f6" => ~"C", ~"f7" => null},
         #{~"f1" => ~"name", ~"f2" => ~"text", ~"f3" => NameRequired, ~"f4" => ~"", ~"f5" => ~"", ~"f6" => ~"C", ~"f7" => null}],
        Rules,
        [~"CREATE UNIQUE INDEX members_pkey ON app.members USING btree (id)"],
        false, []])).

database(zev_sqlite, Test) ->
    File = filename:join(os:getenv("TMPDIR", "/tmp"), binary:encode_hex(crypto:strong_rand_bytes(12))),
    try run(zev_sqlite, File, Test) after file:delete(File) end;
database(zev_libsql, Test) ->
    run(zev_libsql, zev_libsql_fixture:options(), Test);
database(zev_postgres, Test) ->
    zev_pg_test:with_schema(fun(Options) -> run(zev_postgres, Options, Test) end).

%% Apply external DDL through a second connection while the store is open.
run(A, Options, Test) ->
    {ok, S} = zev_store:open(A, Options, library:models()),
    try
        {ok, C} = A:open(Options),
        try
            Exec = fun(SQL) -> exec(A, C, iolist_to_binary(SQL)) end,
            Test(S, Exec)
        after A:close(C) end
    after zev_store:close(S) end.

exec(zev_sqlite, C, SQL) -> ok = esqlite3:exec(C, SQL);
exec(zev_libsql, C, SQL) ->
    {ok, []} = zev_libsql_hrana:standalone(C, SQL, []);
exec(zev_postgres, C, SQL) -> ok = zev_postgres:command(C, SQL).

changed(S, Exec) ->
    ok = zev_store:migrate(S),
    ?assertEqual({ok, #{}}, zev_inspect:drift(S)),
    ?assertEqual({ok, []}, zev_store:plan(S)),
    #{indexes := [Due | _]} = library_loan:schema(),
    Exec(["DROP INDEX ", zev_index:name(loans, Due)]),
    Exec("ALTER TABLE members DROP COLUMN name"),
    Exec("ALTER TABLE members ADD COLUMN name TEXT DEFAULT 'Private'"),
    Exec("ALTER TABLE books ADD COLUMN shelf INTEGER"),
    Changes = #{loans => [{missing_index, Due}], members => [{changed_column, ~"name"}],
                books => [{extra_column, ~"shelf"}]},
    ?assertEqual({ok, Changes}, zev_inspect:drift(S)),
    %% A previously ready connection must recheck the schema after seeing drift.
    ?assertEqual({error, {schema_drift, books}}, zev_store:all(S, library_loan)),
    ?assertEqual({error, {schema_drift, books}}, zev_store:migrate(S)),
    ?assertEqual({ok, Changes}, zev_inspect:drift(S)),
    Exec("DROP TABLE receipts"),
    ?assertEqual({ok, Changes#{receipts => [missing_table]}}, zev_inspect:drift(S)).

pending(S, Exec) ->
    ?assertEqual({ok, #{}}, zev_inspect:drift(S)),
    ?assertMatch({error, {migration_required, [_ | _]}}, zev_store:all(S, library_book)),
    ok = zev_store:migrate(S),
    ok = zev_store:transaction(S, fun(Tx) ->
        ?assertEqual({error, in_transaction}, zev_inspect:drift(Tx)),
        ?assertEqual({error, busy}, zev_inspect:drift(S))
    end),
    Exec("ALTER TABLE members RENAME COLUMN name TO full_name"),
    ?assertEqual({ok, #{members => [{missing_column, ~"name"}, {extra_column, ~"full_name"}]}},
                 zev_inspect:drift(S)).

malformed(S, Exec) ->
    ok = zev_store:migrate(S),
    Exec("ALTER TABLE _zev_schema ADD COLUMN extra TEXT"),
    ?assertEqual({error, {schema_drift, '_zev_schema'}}, zev_inspect:drift(S)).

unrecognized(S, Exec) ->
    ok = zev_store:migrate(S),
    Exec(~B|CREATE INDEX "ad hoc" ON members(name)|),
    ?assertEqual({ok, #{members => [indexes]}}, zev_inspect:drift(S)),
    ?assertEqual({error, {schema_drift, members}}, zev_store:plan(S)).

unsupported_test() ->
    {ok, S} = zev_store:open(zev_memory, [], library:models()),
    try ?assertEqual({error, unsupported}, zev_inspect:drift(S))
    after zev_store:close(S) end.
