-module(zev_index_tests).
-include_lib("eunit/include/eunit.hrl").
-export([schema/0]).

%% Vary one model declaration without generating a module per test case.
schema() ->
    #{table => copies, fields => #{title => #{type => text, required => true}, due => date},
      indexes => get(?MODULE)}.

normalize(Indexes) ->
    put(?MODULE, Indexes),
    try maps:get(indexes, zev_model:normalize(?MODULE))
    after erase(?MODULE) end.

declarations_test() ->
    Full = #{on => [title]},
    Partial = #{on => [title, id], where => #{due => null}},
    ?assertEqual([Full, Partial], normalize([Full#{where => #{}}, Partial])),
    ?assertError({duplicate_index, ?MODULE}, normalize([Full, Full#{where => #{}}])),
    ?assertError({invalid_indexes, ?MODULE}, normalize(Full)),
    [?assertError({invalid_index, ?MODULE, I}, normalize([I])) ||
        I <- [#{}, #{on => []}, #{on => [id, id]}, #{on => [id | bad]}, #{on => [revision]},
              #{on => [missing]}, Full#{unique => true}, Full#{where => #{title => null}},
              Full#{where => #{missing => null}}, Full#{where => #{due => {2026,12,1}}}]].

migration_test_() ->
    Sqlite = fun(Fun) ->
        {ok, C} = zev_sqlite:open(":memory:"),
        try Fun(zev_sqlite, C) after zev_sqlite:close(C) end
    end,
    Postgres = fun(Fun) ->
        zev_pg_test:with_schema(fun(Options) ->
            {ok, C} = zev_postgres:open(Options),
            try Fun(zev_postgres, C) after zev_postgres:close(C) end
        end)
    end,
    Backends = case zev_pg_test:enabled() of
        true -> [Sqlite, Postgres];
        false -> [Sqlite]
    end,
    [fun() -> Run(Test) end || Run <- Backends, Test <- [fun extend/2, fun atomic/2, fun drift/2]].

exec(zev_sqlite, C, SQL) -> ok = esqlite3:exec(C, iolist_to_binary(SQL));
exec(zev_postgres, C, SQL) -> ok = zev_postgres:command(C, iolist_to_binary(SQL)).

%% An index can use a field added in the same migration. It must also
%% survive subsequent column additions and a fresh schema comparison.
extend(A, C) ->
    Field = #{type => text, unique => false, required => false},
    Spec = #{table => copies, fields => #{title => Field}},
    ok = A:migrate(C, #{copy => Spec}),
    Full = #{on => ['order', title]},
    Columns = #{title => Field, 'order' => Field},
    New = Spec#{fields := Columns, indexes => [Full]},
    ?assertEqual({ok, [{add, copies, 'order'}, {index, copies, Full}]}, A:plan(C, #{copy => New})),
    ok = A:migrate(C, #{copy => New}),
    Later = #{copy => New#{fields := Columns#{author => Field}}},
    ?assertEqual({ok, [{add, copies, author}]}, A:plan(C, Later)),
    ok = A:migrate(C, Later),
    ?assertEqual({ok, []}, A:plan(C, Later)).

%% Block only the second CREATE INDEX. The first and any journal entries
%% must disappear with the failed migration.
atomic(A, C) ->
    #{library_loan := #{indexes := [First, Second]} = Loan} = New = zev_model:schemas(library:models()),
    Old = New#{library_loan := Loan#{indexes := []}},
    ok = A:migrate(C, Old),
    Name = zev_index:name(loans, Second),
    exec(A, C, ["CREATE TABLE ", Name, " (x integer)"]),
    Expected = {ok, [{index, loans, First}, {index, loans, Second}]},
    ?assertEqual(Expected, A:plan(C, New)),
    ?assertMatch({error, _}, A:migrate(C, New)),
    ?assertEqual({ok, []}, A:plan(C, Old)),
    ?assertEqual(Expected, A:plan(C, New)),
    exec(A, C, ["DROP TABLE ", Name]),
    ok = A:migrate(C, New),
    ?assertEqual({ok, []}, A:plan(C, New)).

drift(A, C) ->
    #{library_loan := #{indexes := [First | _]}} = Models = zev_model:schemas(library:models()),
    ok = A:migrate(C, Models),
    Name = zev_index:name(loans, First),
    Drop = fun() -> exec(A, C, ["DROP INDEX ", Name]) end,
    Drop(),
    ?assertEqual({ok, #{loans => [{missing_index, First}]}}, A:drift(C, Models)),
    Error = {error, {schema_drift, loans}},
    ?assertEqual(Error, A:plan(C, Models)),
    [begin
        exec(A, C, ["CREATE INDEX ", Name, " ON loans ", Definition]),
        ?assertEqual({ok, #{loans => [{changed_index, First}]}}, A:drift(C, Models)),
        ?assertEqual(Error, A:plan(C, Models)),
        ?assertEqual(Error, A:migrate(C, Models)),
        Drop()
    end || Definition <- ["(id, due) WHERE returned IS NULL", "(due, id) WHERE returned IS NOT NULL"]],
    exec(A, C, zev_index:sql(loans, First)),
    ?assertEqual({ok, #{}}, A:drift(C, Models)),
    ?assertEqual({ok, []}, A:plan(C, Models)).
