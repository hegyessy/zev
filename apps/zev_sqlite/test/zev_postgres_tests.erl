-module(zev_postgres_tests).
-include_lib("eunit/include/eunit.hrl").

postgres_test_() ->
    case zev_pg_test:enabled() of
        false -> [];
        true -> [{atom_to_list(Name), fun() -> zev_pg_test:with_schema(Test) end}
                 || {Name, Test} <- [{maintenance, fun maintenance/1},
                                    {row_locks, fun row_locks/1},
                                    {snapshot_busy, fun snapshot_busy/1},
                                    {snapshot_recovery, fun snapshot_recovery/1},
                                    {read_reuse, fun read_reuse/1},
                                    {read_capacity, fun read_capacity/1},
                                    {native_columns, fun native_columns/1},
                                    {timestamp, fun timestamp/1},
                                    {unsafe_migration, fun unsafe_migration/1},
                                    {atomic_migration, fun atomic_migration/1},
                                    {rollback_failure, fun rollback_failure/1},
                                    {native_transaction, fun native_transaction/1},
                                    {report_types, fun report_types/1},
                                    {lost_reply, fun lost_reply/1},
                                    {commit_status, fun commit_status/1}]]
    end.

maintenance(Options) ->
    Config = #{adapter => zev_postgres, database => Options, models => library:models()},
    Create = fun(S) -> zev_store:create(S, library_member, #{name => ~"Ada"}) end,
    Seed = fun(Fun) -> zev_store:maintenance(seed, Config#{seed => Fun}, []) end,
    ok = zev_store:maintenance(status, Config, []),
    ?assertThrow({database_error, _}, Seed(Create)),
    ok = zev_store:maintenance(setup, Config, []),
    ?assertThrow({database_error, _}, Seed(fun(S) -> {ok, _} = Create(S), {error, cancelled} end)),
    ok = Seed(fun(S) ->
        {ok, []} = zev_store:all(S, library_member),
        Create(S)
    end),
    {ok, Store} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ?assertMatch({ok, [#{name := ~"Ada"}]}, zev_store:all(Store, library_member))
    after zev_store:close(Store) end.

%% Hold a point read open long enough to distinguish a row lock, a global
%% lock and an unprotected competing reader. No timing sleeps are needed.
row_locks(Options) ->
    {ok, First} = zev_store:open(zev_postgres, Options, library:models()),
    {ok, Second} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ok = zev_store:migrate(First),
        {ok, []} = zev_store:plan(Second),
        {ok, #{id := A}} = zev_store:create(First, library_book, #{title => ~"Dune"}),
        {ok, #{id := B}} = zev_store:create(First, library_book, #{title => ~"Emma"}),
        {ok, #{id := M}} = zev_store:create(First, library_member, #{name => ~"Kim"}),
        Due = {2027,1,1},
        ok = zev_store:transaction(First, fun(Tx) ->
            {ok, _} = zev_store:get(Tx, library_book, A),
            {ok, _} = library:checkout(Second, B, M, Due),
            ?assertEqual({error, busy}, library:checkout(Second, A, M, Due)),
            ok
        end),
        ?assertMatch({ok, [#{book_id := B}]}, zev_store:all(Second, library_loan)),
        {ok, _} = library:checkout(Second, A, M, Due)
    after
        zev_store:close(First),
        zev_store:close(Second)
    end.

with_session(Options, Test) ->
    {ok, C} = zev_postgres:open(Options),
    try Test(C) after zev_postgres:close(C) end.

%% A lock timeout aborts a PostgreSQL statement. Handle it and keep reading.
snapshot_busy(Options) ->
    {ok, S} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ok = zev_store:migrate(S),
        {ok, #{id := Id} = Member} = zev_store:create(S, library_member, #{name => ~"Ada"}),
        with_session(Options, fun(C) ->
            ok = zev_postgres:begin_tx(C),
            ok = zev_postgres:command(C, "LOCK TABLE books IN ACCESS EXCLUSIVE MODE"),
            ok = zev_store:snapshot(S, fun(View) ->
                ?assertEqual({error, busy}, zev_store:all(View, library_book)),
                ?assertEqual({ok, Member}, zev_store:get(View, library_member, Id))
            end),
            ok = zev_postgres:rollback(C)
        end),
        %% A failed parse must leave room for the same read to succeed.
        ?assertEqual(1, prepared(S)),
        ?assertEqual({ok, []}, zev_store:all(S, library_book)),
        ?assertEqual(2, prepared(S))
    after zev_store:close(S) end.

%% A recovery point must survive repeated errors without advancing the view.
snapshot_recovery(Options) ->
    {ok, Reader} = zev_store:open(zev_postgres, Options, library:models()),
    {ok, Writer} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ok = zev_store:migrate(Reader),
        {ok, #{id := Id} = Original} = zev_store:create(Writer, library_member, #{name => ~"Ada"}),
        %% This time the timeout happens when executing an existing statement.
        {ok, []} = zev_store:all(Reader, library_book),
        Changed = zev_store:snapshot(Reader, fun(View) ->
            {ok, Original} = zev_store:get(View, library_member, Id),
            {ok, Updated} = zev_store:update(Writer, Original, #{name => ~"Ada Lee"}),
            with_session(Options, fun(C) ->
                ok = zev_postgres:begin_tx(C),
                ok = zev_postgres:command(C, "LOCK TABLE books IN ACCESS EXCLUSIVE MODE"),
                [begin
                    ?assertEqual({error, busy}, zev_store:all(View, library_book)),
                    ?assertEqual({ok, Original}, zev_store:get(View, library_member, Id))
                end || _ <- [first, second]],
                ok = zev_postgres:rollback(C)
            end),
            ?assertEqual({ok, []}, zev_store:all(View, library_book)),
            Updated
        end),
        ?assertEqual({ok, Changed}, zev_store:get(Reader, library_member, Id))
    after
        zev_store:close(Writer),
        zev_store:close(Reader)
    end.

%% Inspect the server through the store's own session. The inspection
%% itself is native SQL, so it must leave the count unchanged.
prepared(S) ->
    {ok, [{~"force_custom_plan", Count}]} = zev_store:transaction(S, fun(Tx) ->
        zev_sql:select(Tx, ~"""
            SELECT current_setting('plan_cache_mode'), count(*)
            FROM pg_prepared_statements
            """, [])
    end),
    Count.

read_reuse(Options) ->
    {ok, S} = zev_store:open(zev_postgres, Options, library:models()),
    {ok, Other} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ok = zev_store:migrate(S),
        #{today := Day} = library_fixtures:namesakes(S),
        Read = fun(View, Size) -> library:loans(View, library:overdue(Day), Size) end,
        {ok, #{rows := [First]}} = Read(S, 1),
        ?assertEqual(3, prepared(S)),
        {ok, #{rows := [First, _, _]}} = zev_store:snapshot(S, fun(V) -> Read(V, 3) end),
        ?assertEqual(3, prepared(S)),
        ?assertEqual(0, prepared(Other)),
        {ok, #{rows := [First, _]}} = Read(Other, 2),
        ?assertEqual(3, prepared(Other))
    after
        zev_store:close(S),
        zev_store:close(Other)
    end.

read_capacity(Options) ->
    {ok, S} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ok = zev_store:migrate(S),
        {ok, Book} = zev_store:create(S, library_book, #{title => ~"Emma"}),
        Read = fun(N) ->
            Where = lists:duplicate(N, {id, gt, 0}),
            zev_store:all(S, library_book, #{where => Where})
        end,
        %% Exceed the 4 KiB statement cache limit within the public
        %% 128-comparison budget. Each qualified null check takes 29 bytes
        %% plus the AND separating it from the next one.
        ?assertEqual({error, invalid_query}, Read(129)),
        Long = #{where => lists:duplicate(128, {catalog_number, eq, null})},
        ?assertEqual({ok, [Book]}, zev_store:all(S, library_book, Long)),
        ?assertEqual(0, prepared(S)),
        [?assertEqual({ok, [Book]}, Read(N)) || N <- lists:seq(1, 20)],
        ?assertEqual(16, prepared(S)),
        ?assertEqual({ok, [Book]}, Read(1))
    after zev_store:close(S) end.

native_columns(Options) ->
    with_session(Options, fun(C) ->
        Models = zev_model:schemas(library:models()),
        ok = zev_postgres:migrate(C, Models),
        ?assertEqual({ok, [{~"int8"}, {~"text"}, {~"bool"}, {~"text"}, {~"date"}, {~"text"}]},
            zev_postgres:query(C, ~"""
                SELECT t.typname::text FROM pg_attribute a JOIN pg_type t ON t.oid = a.atttypid
                WHERE a.attrelid = 'books'::regclass AND a.attnum > 0 ORDER BY a.attnum
                """, [])),
        ok = zev_postgres:command(C, "ALTER TABLE loans DISABLE TRIGGER ALL"),
        ?assertEqual({error, {schema_drift, loans}}, zev_postgres:plan(C, Models)),
        ?assertEqual({ok, #{loans => [triggers]}}, zev_postgres:drift(C, Models)),
        ok = zev_postgres:command(C, "ALTER TABLE loans ENABLE TRIGGER ALL"),
        ?assertEqual({ok, []}, zev_postgres:plan(C, Models)),
        ok = zev_postgres:command(C, "ALTER TABLE books ADD COLUMN extra text"),
        ?assertEqual({error, {schema_drift, books}}, zev_postgres:plan(C, Models)),
        ?assertEqual({error, {schema_drift, books}}, zev_postgres:migrate(C, Models))
    end).

timestamp(Options) ->
    with_session(Options, fun(C) ->
        At = {{2024,2,29},{4,5,6}},
        Field = #{type => timestamp, required => true, unique => false, default => At},
        Models = catalog(#{added => Field}),
        ok = zev_postgres:migrate(C, Models),
        ?assertEqual({ok, []}, zev_postgres:plan(C, Models)),
        {ok, []} = zev_postgres:query(C, "INSERT INTO books (revision) VALUES ('v1')", []),
        ?assertEqual({ok, [{true}]}, zev_postgres:query(C,
            "SELECT added = TIMESTAMPTZ '2024-02-28 23:05:06-05' FROM books", [])),
        ?assertMatch({error, _}, zev_postgres:query(C,
            "UPDATE books SET added = TIMESTAMPTZ '2024-02-29 04:05:06.5+00'", []))
    end).

catalog(Fields) -> #{book => #{table => books, fields => Fields}}.

unsafe_migration(Options) ->
    with_session(Options, fun(C) ->
        Text = #{type => text, required => false, unique => false},
        ok = zev_postgres:command(C, "CREATE TABLE books(id int)"),
        ?assertEqual({error, {unmanaged_table, books}}, zev_postgres:migrate(C, catalog(#{}))),
        ok = zev_postgres:command(C, "ALTER TABLE books RENAME TO legacy"),
        ok = zev_postgres:migrate(C, catalog(#{})),
        {ok, []} = zev_postgres:query(C, "INSERT INTO books(revision) VALUES ($1)", [~"v1"]),
        [begin
            Bad = catalog(#{note => Text, title => Spec}),
            ?assertEqual({error, {unsafe_addition, books, title}}, zev_postgres:migrate(C, Bad)),
            ?assertEqual({ok, []}, zev_postgres:plan(C, catalog(#{})))
        end || Spec <- [Text#{required := true}, Text#{unique := true}]],
        Fields = #{title => Text#{required := true, default => ~"O'Brien"}},
        ok = zev_postgres:migrate(C, catalog(Fields)),
        ?assertEqual({ok, [{~"v1", ~"O'Brien"}]},
                     zev_postgres:query(C, "SELECT revision, title FROM books", [])),
        ?assertEqual({error, {changed_field, books, ~"title"}},
                     zev_postgres:plan(C, catalog(#{title => Text}))),
        ?assertEqual({error, {removed_field, books, ~"title"}}, zev_postgres:migrate(C, catalog(#{}))),
        ?assertEqual({ok, []}, zev_postgres:plan(C, catalog(Fields)))
    end).

atomic_migration(Options) ->
    with_session(Options, fun(C) ->
        %% An existing type blocks the second table after the first DDL succeeds.
        ok = zev_postgres:command(C, "CREATE TYPE loans AS ENUM ('reserved')"),
        Models = zev_model:schemas(library:models()),
        ?assertMatch({error, _}, zev_postgres:migrate(C, Models)),
        ?assertEqual({ok, [{true, true}]}, zev_postgres:query(C,
            "SELECT to_regclass('books') IS NULL, to_regclass('_zev_schema') IS NULL", [])),
        ok = zev_postgres:command(C, "DROP TYPE loans"),
        ok = zev_postgres:migrate(C, Models)
    end).

report_types(Options) ->
    {ok, S} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ok = zev_store:migrate(S),
        ok = zev_store:transaction(S, fun(Tx) ->
            SQL = ~"SELECT $1::smallint, $2::date, $3::boolean",
            Day = {2024,2,29},
            [?assertEqual({error, invalid_parameters}, zev_sql:select(Tx, SQL, Bad))
                || Bad <- [[32768, Day, true], [1, ~"Thursday", true], [1, Day, 0]]],
            ?assertMatch({error, {sql, ~"22012", _}},
                         zev_sql:select(Tx, ~"SELECT 1 / $1::integer", [0])),
            ?assertEqual({ok, [{42, Day, true}]}, zev_sql:select(Tx, SQL, [42, Day, true])),
            ok
        end)
    after zev_store:close(S) end.

native_transaction(Options) ->
    with_session(Options, fun(C) ->
        Models = zev_model:schemas(library:models()),
        ok = zev_postgres:migrate(C, Models),
        ok = zev_postgres:begin_tx(C),
        Op = {insert, #{title => ~"Dune"}, ~"first"},
        {ok, #{id := Id}} = zev_postgres:execute(C, maps:get(library_book, Models), Op, transaction),
        SQL = "SELECT title FROM books WHERE id = $1",
        ?assertEqual({ok, [{~"Dune"}]}, zev_postgres:query(C, SQL, [Id])),
        ok = zev_postgres:rollback(C),
        ?assertEqual({ok, []}, zev_postgres:query(C, SQL, [Id]))
    end).

lost_reply(Options) ->
    {ok, Observer} = zev_store:open(zev_postgres, Options, library:models()),
    try
        ok = zev_store:migrate(Observer),
        {ok, S} = zev_store:open(zev_lost_reply, {zev_postgres, Options, after_commit}, library:models()),
        Result = zev_store:transaction(S, fun(Tx) ->
            zev_store:create(Tx, library_book, #{title => ~"Dune"})
        end),
        ?assertEqual({error, unavailable}, Result),
        ?assertEqual({error, unavailable}, zev_store:all(S, library_book)),
        ?assertMatch({ok, [#{title := ~"Dune"}]}, zev_store:all(Observer, library_book))
    after zev_store:close(Observer) end.

commit_status(Options) ->
    with_session(Options, fun(C) ->
        ok = zev_postgres:begin_tx(C),
        {error, _} = zev_postgres:query(C, "SELECT 1/0", []),
        ?assertEqual({error, unavailable}, zev_postgres:commit(C))
    end).

%% Let a real session execute BEGIN and the migration lock. Simulate a
%% failed rollback while the transaction is still open. Only the adapter's
%% close can retire this connection and release the lock.
rollback_failure(Options) ->
    {Pid, Watch} = spawn_monitor(fun() ->
        {ok, C} = zev_postgres:open(Options),
        forward(C)
    end),
    Invalid = #{book => #{table => pg_reserved, fields => #{}}},
    try
        ?assertEqual({error, {reserved_table, pg_reserved}}, zev_postgres:migrate(Pid, Invalid)),
        receive
            {'DOWN', Watch, process, Pid, Reason} -> ?assertEqual(normal, Reason)
        after 1000 -> error(session_not_retired)
        end,
        with_session(Options, fun(C) ->
            ?assertEqual({error, {reserved_table, pg_reserved}}, zev_postgres:migrate(C, Invalid)),
            ?assertEqual({ok, []}, zev_postgres:plan(C, #{}))
        end)
    after exit(Pid, kill), demonitor(Watch, [flush]) end.

forward(C) ->
    receive
        {'$gen_call', From, {command, epgsql_cmd_squery, SQL}} when SQL =:= "ROLLBACK"; SQL =:= ~"ROLLBACK" ->
            gen_server:reply(From, {error, closed}),
            receive
                {'$gen_cast', stop} ->
                    Ref = monitor(process, C),
                    ok = zev_postgres:close(C),
                    receive {'DOWN', Ref, process, C, normal} -> ok end
            end;
        {'$gen_call', From, Request} ->
            gen_server:reply(From, gen_server:call(C, Request)),
            forward(C)
    end.
