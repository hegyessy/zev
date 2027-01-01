-module(zev_inspect_tests).
-include_lib("eunit/include/eunit.hrl").

trace_test_() ->
    Backends = case zev_pg_test:enabled() of
        true -> [zev_sqlite, {zev_postgres, zev_pg_test:connection()}];
        false -> [zev_sqlite]
    end ++ [zev_libsql || os:getenv("ZEV_TEST_LIBSQL_PORT") =/= false],
    [fun() -> temporary(Backend, library:models(), Test) end
        || Backend <- Backends, Test <- [fun dashboard/1, fun associations/1,
                                        fun filters/1, fun pages/1, fun summaries/1,
                                        fun modes/1, fun writes/1, fun native/1, fun isolation/1,
                                        fun(S) -> sql(S, Backend) end, fun nested_sql/1,
                                        fun large_sql/1]].

temporary(zev_libsql, Models, Test) -> zev_libsql_fixture:temporary(Models, Test);
temporary(Backend, Models, Test) -> zev_store:temporary(Backend, Models, Test).

dashboard(S) ->
    #{today := Day} = library_fixtures:namesakes(S),
    Expected = library:dashboard(S, Day),
    %% Two member selects serve different purposes. Grouping by model and
    %% operation alone would report a repeat here.
    {Expected, #{queries := 5, omitted := 0, duration_us := Time, statements := Calls,
                 repeated := [], ungrouped_reads := 0}} =
        zev_inspect:trace(S, fun(Store) -> library:dashboard(Store, Day) end),
    ?assert(is_integer(Time) andalso Time >= 0),
    ?assertEqual([{library_loan, select, 3}, {library_book, select, 3},
                  {library_member, select, 2}, {library_loan, summary, 2},
                  {library_member, select, 0}],
                 [{M, Op, N} || #{model := M, operation := Op, rows := N,
                                   mode := snapshot, status := ok} <:- Calls]),
    [?assert(is_integer(T) andalso T >= 0) || #{duration_us := T} <:- Calls].

associations(S) ->
    library_fixtures:namesakes(S),
    {Books, #{queries := 6, statements := [_ | Lookups], repeated := [Read]}} = zev_inspect:trace(S, fun(Store) ->
        {ok, Loans} = zev_store:all(Store, library_loan),
        [zev_store:get(Store, library_book, Id) || #{book_id := Id} <:- Loans]
    end),
    ?assertMatch(#{model := library_book, operation := select, mode := standalone,
                   where := [{id, eq}], limited := true, order_by := [{id, asc}],
                   first := 2, calls := 5, rows := 5, errors := 0}, Read),
    ?assertEqual(lists:sum([T || #{duration_us := T} <:- Lookups]), maps:get(duration_us, Read)),
    {Books, #{queries := 2, repeated := []}} = zev_inspect:trace(S, fun(Store) ->
        {ok, Loaded} = zev_store:all(Store, library_loan, #{include => [book]}),
        [{ok, B} || #{book := B} <:- Loaded]
    end),
    {{ok, #{rows := [_]}}, #{statements := [#{rows := 2}]}} =
        zev_inspect:trace(S, fun(Store) -> zev_store:page(Store, library_loan, #{limit => 1}) end).

filters(S) ->
    Read = fun(Db, Predicates, Size) ->
        {ok, []} = zev_store:all(Db, library_book, #{where => Predicates, limit => Size})
    end,
    {ok, #{repeated := Repeats} = Trace} = zev_inspect:trace(S, fun(Db) ->
        [begin
            Read(Db, [{catalog_number, eq, Name}], Size),
            Read(Db, [{catalog_number, eq, null}], Size),
            Read(Db, [{loans, none, [{due, lt, Day}]}], Size)
        end || {Name, Size, Day} <- [{~"Private", 1, {2026,1,1}}, {~"Other", 3, {2026,2,1}}]],
        Read(Db, [{loans, any, [{due, lt, {2026,1,1}}]}], 1),
        Read(Db, [{catalog_number, eq, ~"Third"}], 2),
        ok
    end),
    ?assertMatch([#{where := [{catalog_number, eq}], calls := 3, first := 1},
                  #{where := [{catalog_number, is_null}], calls := 2, first := 2},
                  #{where := [{related, none, id, loans, book_id, [{due, lt}]}],
                    calls := 2, first := 3}], Repeats),
    ?assertEqual(nomatch, binary:match(term_to_binary(Trace), ~"Private")).

pages(S) ->
    New = [zev_model:change(library_member, #{name => Name})
           || Name <- [~"Private A", ~"Private B", ~"Private C"]],
    {ok, _} = zev_store:save_all(S, New),
    {done, #{repeated := [Read]} = Trace} = zev_inspect:trace(S, #{sql => true}, fun(Db) ->
        Q = #{order_by => [{name, asc}], limit => 1},
        {ok, #{next := Second}} = zev_store:page(Db, library_member, Q),
        {ok, #{next := Third}} = zev_store:page(Db, Second),
        {ok, #{next := done}} = zev_store:page(Db, Third),
        done
    end),
    #{statements := [#{sql := First}, #{sql := Next}, #{sql := Next}]} = Trace,
    ?assertEqual(nomatch, binary:match(First, ~"WHERE")),
    ?assertNotEqual(nomatch, binary:match(Next, ~" > $3")),
    ?assertNotEqual(nomatch, binary:match(Next, ~"LIMIT $4")),
    ?assertMatch(#{first := 2, calls := 2, where := [seek], rows := 3}, Read),
    ?assertEqual(nomatch, binary:match(term_to_binary(Trace), ~"Private")).

summaries(S) ->
    #{today := Day} = library_fixtures:namesakes(S),
    {ok, #{repeated := [Read]}} = zev_inspect:trace(S, fun(Db) ->
        {ok, _} = library:overdue_by_member(Db, Day),
        {ok, _} = library:overdue_by_member(Db, {2026,12,19}),
        {ok, _} = zev_store:summarize(Db, library_loan, #{
            group_by => member_id, where => library:overdue(Day),
            select => #{books => count, oldest => {max, due}},
            order_by => [{books, desc}, {oldest, asc}]}),
        ok
    end),
    ?assertMatch(#{operation := summary, calls := 2, group_by := member_id,
                   select := #{books := count, oldest := {min, due}},
                   where := [{returned, is_null}, {due, lt}]}, Read).

modes(S) ->
    Read = fun(Db) -> zev_store:all(Db, library_book) end,
    {ok, #{queries := 4, repeated := [Only]}} = zev_inspect:trace(S, fun(Db) ->
        {ok, []} = Read(Db),
        {ok, []} = zev_store:transaction(Db, fun(Tx) ->
            {error, busy} = Read(Db),
            Read(Tx)
        end),
        {ok, []} = zev_store:snapshot(Db, Read),
        ok
    end),
    ?assertMatch(#{mode := standalone, calls := 2, errors := 1, rows := 0}, Only).

writes(S) ->
    New = zev_model:change(library_member, #{name => ~"Private"}),
    {{ok, [A, B]}, #{queries := 1, statements := [#{operation := save_all, rows := 2,
                                                   mode := transaction}]} = Trace} =
        zev_inspect:trace(S, fun(Store) -> zev_store:save_all(Store, [New, New]) end),
    ?assertEqual(nomatch, binary:match(term_to_binary(Trace), ~"Private")),
    {cancel, #{statements := [#{operation := delete, rows := 1}]}} =
        zev_inspect:trace(S, fun(Store) ->
            zev_store:transaction(Store, fun(Tx) -> ok = zev_store:delete(Tx, A), cancel end)
        end),
    ?assertError(interrupted, zev_inspect:trace(S, fun(Store) ->
        zev_store:transaction(Store, fun(Tx) ->
            ok = zev_store:delete(Tx, B),
            error(interrupted)
        end)
    end)),
    ?assertEqual({ok, [A, B]}, zev_store:all(S, library_member)),
    {{error, invalid_query}, #{queries := 0}} =
        zev_inspect:trace(S, fun(Store) -> zev_store:all(Store, library_member, #{limit => 0}) end).

native(S) ->
    SQL = ~"SELECT name FROM members WHERE name = $1 OR name = 'Private SQL'",
    {{ok, [{~"Private name"}]}, #{statements := [Insert, Select, Failed]} = Trace} =
        zev_inspect:trace(S, #{sql => true}, fun(Store) ->
            zev_store:transaction(Store, fun(Tx) ->
                {ok, _} = zev_store:create(Tx, library_member, #{name => ~"Private name"}),
                Rows = zev_sql:select(Tx, SQL, [~"Private name"]),
                {error, {sql, _, _}} = zev_sql:select(Tx, ~B|SELECT * FROM "Private table"|, []),
                Rows
            end)
        end),
    ?assertEqual([], [SQLText || #{sql := SQLText} <- [Insert, Select, Failed]]),
    ?assertMatch(#{operation := insert, mode := transaction, rows := 1}, Insert),
    ?assertMatch(#{operation := select_sql, mode := transaction, rows := 1}, Select),
    ?assertMatch(#{operation := select_sql, status := error}, Failed),
    ?assertEqual(nomatch, binary:match(term_to_binary(Trace), ~"Private")).

isolation(S) ->
    Read = fun(T) -> zev_store:all(T, library_book) end,
    Parent = self(),
    {{done, Inner}, #{queries := 3, statements := [_, Inner, _],
                      repeated := [#{calls := 3}]}} = zev_inspect:trace(S, fun(Store) ->
        spawn(fun() -> Parent ! {other, zev_inspect:trace(Store, Read)} end),
        receive {other, {{ok, []}, #{queries := 1}}} -> ok after 2000 -> error(timeout) end,
        zev_store:temporary(library:models(), Read),
        {ok, []} = Read(S),
        {{ok, []}, #{queries := 1, statements := [Call], repeated := []}} = zev_inspect:trace(Store, Read),
        ?assertThrow(stop, zev_inspect:trace(Store, fun(T) -> Read(T), throw(stop) end)),
        {done, Call}
    end).

sql(S, Backend) ->
    #{today := Day, first := Id} = library_fixtures:namesakes(S),
    {{ok, #{overdue := [_, _, _]}}, #{statements := Calls} = Trace} =
        zev_inspect:trace(S, #{sql => true}, fun(Db) -> library:dashboard(Db, Day) end),
    [Loans, Books, _, Summary, Clear] = [Text || #{sql := Text} <:- Calls],
    ?assertNotEqual(nomatch, binary:match(Loans, ~" < $1")),
    ?assertNotEqual(nomatch, binary:match(Summary, ~"COUNT(*)")),
    ?assertNotEqual(nomatch, binary:match(Clear, ~"NOT EXISTS")),
    ?assertEqual(nomatch, binary:match(term_to_binary(Trace), [~"Ada Lee", ~"2026-12-21"])),
    Get = fun(Db) -> zev_store:get(Db, library_member, Id) end,
    {{ok, Member}, #{statements := [#{sql := Plain}, Busy, #{sql := Locked}]}} =
        zev_inspect:trace(S, #{sql => true}, fun(Db) ->
            {ok, M} = zev_store:snapshot(Db, Get),
            zev_store:transaction(Db, fun(Tx) ->
                {error, busy} = Get(Db),
                {ok, M} = Get(Tx)
            end)
        end),
    ?assertMatch(#{name := ~"Ada Lee"}, Member),
    ?assertNot(maps:is_key(sql, Busy)),
    ?assertEqual(nomatch, binary:match(Plain, ~"FOR UPDATE")),
    case Backend of
        A when A =:= zev_sqlite; A =:= zev_libsql ->
            ?assertNotEqual(nomatch, binary:match(Books, ~" IN ($1, $2, $3)")),
            ?assertEqual(Plain, Locked);
        {zev_postgres, _} ->
            ?assertNotEqual(nomatch, binary:match(Books, ~" = ANY($1)")),
            ?assertEqual(<<Plain/binary, " FOR UPDATE">>, Locked)
    end.

nested_sql(S) ->
    Read = fun(Db) -> zev_store:all(Db, library_member, #{where => #{name => ~"Private"}}) end,
    {{{ok, []}, #{statements := [#{sql := Text} = Detail]}}, #{statements := [Plain]}} =
        zev_inspect:trace(S, fun(Db) -> zev_inspect:trace(Db, #{sql => true}, Read) end),
    ?assertEqual(Plain, maps:remove(sql, Detail)),
    ?assertEqual(nomatch, binary:match(Text, ~"Private")),
    ?assertNotEqual(nomatch, binary:match(Text, ~" = $1")),
    {{{ok, []}, #{statements := [Other]}}, #{statements := [#{sql := Text}]}} =
        zev_inspect:trace(S, #{sql => true}, fun(Db) -> zev_inspect:trace(Db, Read) end),
    ?assertNot(maps:is_key(sql, Other)).

large_sql(S) ->
    %% Exceed the SQL trace size while staying within the model query budget.
    Where = lists:duplicate(80, {loans, none, []}),
    {{ok, []}, #{statements := [#{sql := too_large}, #{sql := Text}]}} =
        zev_inspect:trace(S, #{sql => true}, fun(Db) ->
            {ok, []} = zev_store:all(Db, library_book, #{where => Where}),
            zev_store:all(Db, library_book)
        end),
    ?assert(is_binary(Text)).

bounded_test() ->
    zev_store:temporary(library:models(), fun(S) ->
        {ok, #{queries := 103, omitted := 3, statements := Calls,
               repeated := [#{model := library_book, calls := 100},
                            #{model := library_loan, calls := 3, first := 101}]}} =
            zev_inspect:trace(S, fun(Store) ->
                [{ok, []} = zev_store:all(Store, library_book) || _ <- lists:seq(1, 100)],
                [{ok, []} = zev_store:all(Store, library_loan) || _ <- lists:seq(1, 3)],
                ok
            end),
        ?assertEqual(lists:duplicate(100, library_book), [M || #{model := M} <:- Calls])
    end).

%% Once the description budget fills, keep exact counts for admitted
%% reads. Refuse to group a wide filter by just its first few fields.
capacity_test() ->
    zev_store:temporary(library:models(), fun(S) ->
        {ok, #{queries := 36, ungrouped_reads := 3, repeated := [Only]}} =
            zev_inspect:trace(S, fun(Db) ->
                [begin
                    Where = lists:duplicate(N, {title, eq, ~"Dune"}),
                    {ok, []} = zev_store:all(Db, library_book, #{where => Where})
                end || N <- [64 | lists:seq(1, 33)] ++ [33, 1]],
                ok
            end),
        ?assertMatch(#{where := [{title, eq}], first := 2, calls := 2}, Only)
    end).
