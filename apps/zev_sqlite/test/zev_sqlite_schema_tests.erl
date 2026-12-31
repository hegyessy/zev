-module(zev_sqlite_schema_tests).
-include_lib("eunit/include/eunit.hrl").

additive_migration_test() ->
    with_db(fun(Db) ->
        Initial = #{title => (field(text))#{required => true, unique => true}},
        {ok, [{create, books}]} = plan(Db, Initial),
        ?assertEqual([], esqlite3:q(Db, "SELECT name FROM sqlite_schema")),
        ok = migrate(Db, Initial),
        [] = esqlite3:q(Db, "INSERT INTO books (revision, title) VALUES ('original', 'Dune')"),
        Updated = Initial#{
            available => (field(boolean))#{required => true, default => true},
            due => field(date),
            note => (field(text))#{default => ~"O'Brien"}
        },
        ?assertEqual({ok, [{add, books, available}, {add, books, due}, {add, books, note}]},
            plan(Db, Updated)),
        ok = migrate(Db, Updated),
        ?assertEqual({ok, []}, plan(Db, Updated)),
        ok = migrate(Db, Updated),
        ?assertEqual([[4]], esqlite3:q(Db, "SELECT count(*) FROM _zev_schema")),
        ?assertEqual([[1, ~"original", ~"Dune", 1, undefined, ~"O'Brien"]],
            esqlite3:q(Db, "SELECT id, revision, title, available, due, note FROM books")),
        ?assertMatch({error, _}, esqlite3:q(Db, "UPDATE books SET available = 2")),
        ?assertMatch({error, _}, esqlite3:q(Db, "UPDATE books SET due = '2025-02-29'")),
        [] = esqlite3:q(Db, "UPDATE books SET due = '2024-02-29'"),
        Changed = Updated#{available := (field(boolean))#{required => true, default => false}},
        ?assertEqual({error, {changed_field, books, ~"available"}}, migrate(Db, Changed)),
        ?assertEqual({error, {removed_field, books, ~"available"}}, migrate(Db, Initial)),
        ?assertEqual({error, {removed_table, ~"books"}}, zev_sqlite_schema:migrate(Db, #{})),
        ?assertEqual({ok, []}, plan(Db, Updated))
    end).

timestamp_test() ->
    with_db(fun(Db) ->
        ok = migrate(Db, #{}),
        [] = esqlite3:q(Db, "INSERT INTO books (revision) VALUES ('original')"),
        Added = (field(timestamp))#{default => {{2024,2,29}, {4,5,6}}},
        ok = migrate(Db, #{added => Added}),
        ?assertEqual([[~"2024-02-29T04:05:06Z"]], esqlite3:q(Db, "SELECT added FROM books")),
        Update = "UPDATE books SET added = ?",
        [?assertMatch({error, _}, esqlite3:q(Db, Update, [Bad]))
            || Bad <- [~"0000-01-01T00:00:00Z", ~"2025-02-29T00:00:00Z",
                       ~"2024-02-29T24:00:00Z", ~"2024-02-29T04:05:06.1Z",
                       ~"2024-02-29T04:05:06+00:00", ~"invalid"]],
        [?assertEqual([], esqlite3:q(Db, Update, [Value]))
            || Value <- [~"0001-01-01T00:00:00Z", ~"9999-12-31T23:59:59Z", null]]
    end).

unsafe_additions_test() ->
    with_db(fun(Db) ->
        ok = migrate(Db, #{}),
        [begin
            ?assertEqual({error, {unsafe_addition, books, code}},
                migrate(Db, #{author => field(text), code => Spec})),
            ?assertEqual({ok, []}, plan(Db, #{}))
        end || Spec <- [(field(text))#{required => true}, (field(text))#{unique => true},
                        (field(integer))#{references => book, default => 1}]]
    end).

nullable_reference_test() ->
    with_db(fun(Db) ->
        ok = migrate(Db, #{}),
        [] = esqlite3:q(Db, "INSERT INTO books (revision) VALUES ('original')"),
        Ref = (field(integer))#{references => publisher},
        Models = #{book => #{table => books, fields => #{publisher_id => Ref}},
                   publisher => #{table => publishers, fields => #{}}},
        ok = zev_sqlite_schema:migrate(Db, Models),
        ?assertEqual({ok, []}, zev_sqlite_schema:plan(Db, Models)),
        ?assertEqual([[undefined]], esqlite3:q(Db, "SELECT publisher_id FROM books")),
        ?assertMatch({error, _}, esqlite3:q(Db, "UPDATE books SET publisher_id = 1")),
        [] = esqlite3:q(Db, "INSERT INTO publishers (revision) VALUES ('new')"),
        [] = esqlite3:q(Db, "UPDATE books SET publisher_id = 1"),
        ?assertMatch({error, _}, esqlite3:q(Db, "DELETE FROM publishers"))
    end).

drift_test() ->
    with_db(fun(Db) ->
        [] = esqlite3:q(Db, "CREATE TABLE BOOKS (id INTEGER)"),
        ?assertEqual({error, {unmanaged_table, books}}, migrate(Db, #{})),
        [] = esqlite3:q(Db, "ALTER TABLE BOOKS RENAME TO unrelated"),
        ok = migrate(Db, #{}),
        [] = esqlite3:q(Db, "ALTER TABLE books ADD COLUMN price INTEGER"),
        ?assertEqual({error, {schema_drift, books}}, migrate(Db, #{price => field(integer)}))
    end).

atomic_failure_test() ->
    with_db(fun(Db) ->
        %% The existing index makes the second CREATE TABLE fail at execution.
        [] = esqlite3:q(Db, "CREATE TABLE other (x INTEGER)"),
        [] = esqlite3:q(Db, "CREATE INDEX loans ON other(x)"),
        Models = #{book => #{table => books, fields => #{}}, loan => #{table => loans, fields => #{}}},
        ?assertMatch({error, {sqlite, _}}, zev_sqlite_schema:migrate(Db, Models)),
        ?assertEqual([[~"other"]], esqlite3:q(Db, "SELECT name FROM sqlite_schema WHERE type = 'table'")),
        [] = esqlite3:q(Db, "DROP INDEX loans"),
        ok = zev_sqlite_schema:migrate(Db, Models)
    end).

field(Type) -> #{type => Type, required => false, unique => false}.
plan(Db, Fields) -> zev_sqlite_schema:plan(Db, #{book => #{table => books, fields => Fields}}).
migrate(Db, Fields) -> zev_sqlite_schema:migrate(Db, #{book => #{table => books, fields => Fields}}).

with_db(Fun) ->
    {ok, Db} = esqlite3:open(":memory:"),
    try
        [] = esqlite3:q(Db, "PRAGMA foreign_keys = ON"),
        Fun(Db)
    after
        esqlite3:close(Db)
    end.

%% Parentheses, quotes, separators and the journal terminator inside a
%% default are data. A trigger must not obscure an unrelated column change.
inspect_drift_test() ->
    with_db(fun(Db) ->
        Default = ~"Private O'Brien, (x) STRICT;\nCREATE INDEX bogus ON books",
        Fields = #{note => (field(text))#{default => Default}, due => field(date)},
        Schemas = #{book => #{table => books, fields => Fields}},
        ok = zev_sqlite_schema:migrate(Db, Schemas),
        [] = esqlite3:q(Db, "CREATE TRIGGER log_edit AFTER UPDATE ON books BEGIN SELECT 1; END"),
        [] = esqlite3:q(Db, "ALTER TABLE books ADD COLUMN price INTEGER"),
        [] = esqlite3:q(Db, "PRAGMA query_only=ON"),
        ?assertEqual({ok, #{books => [{extra_column, ~"price"}, triggers]}},
                     zev_sqlite_schema:drift(Db, Schemas))
    end).

reserved_table_test() ->
    with_db(fun(Db) ->
        Schema = #{book => #{table => sqlite_books, fields => #{title => field(text)}}},
        ?assertEqual({error, {reserved_table, sqlite_books}}, zev_sqlite_schema:plan(Db, Schema)),
        ?assertEqual({error, {reserved_table, sqlite_books}}, zev_sqlite_schema:migrate(Db, Schema))
    end).
