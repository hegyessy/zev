-module(zev_scope_tests).
-export([schema/0]).
-include_lib("eunit/include/eunit.hrl").

%% A reminder can be unassigned in the database. A through rule requires
%% a visible loan and its owner, even when the reference is nullable.
schema() ->
    #{table => reminders,
      fields => #{loan_id => #{type => integer, references => library_loan}},
      relationships => #{loan => {belongs_to, loan_id}}}.

scope_test_() ->
    Backends = case zev_pg_test:enabled() of
        true -> [zev_sqlite, {zev_postgres, zev_pg_test:connection()}];
        false -> [zev_sqlite]
    end ++ [zev_libsql || os:getenv("ZEV_TEST_LIBSQL_PORT") =/= false],
    [fun() -> temporary(Backend, [?MODULE | library:models()], Test) end
        || Backend <- Backends,
           Test <- [fun boundary/1, fun reads/1, fun related_columns/1, fun writes/1, fun forms/1]].

temporary(zev_libsql, Models, Test) -> zev_libsql_fixture:temporary(Models, Test);
temporary(Backend, Models, Test) -> zev_store:temporary(Backend, Models, Test).

boundary(Db) ->
    Rules = #{library_member => #{name => ~"Ada"}},
    [?assertError(invalid_scope, zev_store:scope(Db, Bad))
        || Bad <- [#{library_book => #{}},
                   #{library_book => #{missing => true}}, #{library_member => #{name => null}},
                   #{library_book => #{available => 1}}, #{library_loan => #{member_id => 0}},
                   #{library_loan => {through, member}}, #{library_member => {through, loans}},
                   Rules#{library_loan => {through, missing}}]],
    S = zev_store:scope(Db, Rules),
    ?assertError(invalid_scope, zev_store:scope(S, Rules)),
    ?assertError({unknown_model, unknown}, zev_store:scope(Db, Rules#{unknown => #{name => ~"Ada"}})),
    %% A model without a rule is as absent as one the store never declared.
    ?assertError({unknown_model, library_loan}, zev_store:all(S, library_loan)),
    ?assertError({unknown_model, library_book}, zev_store:create(S, library_book, #{title => ~"Emma"})),
    [?assertEqual({error, invalid_query}, zev_store:all(S, library_member, Query))
        || Query <- [#{include => [loans]}, #{where => [{loans, none, []}]}]],
    [?assertEqual({error, unsupported}, Admin(S)) || Admin <-
        [fun zev_store:plan/1, fun zev_store:migrate/1, fun zev_store:close/1, fun zev_inspect:drift/1]],
    {ok, Tx} = zev_store:transaction(S, fun(T) ->
        ?assertEqual({error, unsupported}, zev_sql:select(T, ~"SELECT 1", [])),
        {ok, T}
    end),
    ?assertEqual({error, invalid_transaction}, zev_store:all(Tx, library_member)).

cycle_test() ->
    zev_store:temporary([zev_shelf], fun(Db) ->
        ?assertError(invalid_scope, zev_store:scope(Db, #{zev_shelf => {through, parent}}))
    end).

unsupported_test() ->
    {ok, Db} = zev_store:open(zev_memory, ":memory:", library:models()),
    try
        ok = zev_store:migrate(Db),
        S = zev_store:scope(Db, #{library_member => #{name => ~"Ada"}}),
        ?assertEqual({error, unsupported}, zev_store:all(S, library_member)),
        ?assertEqual({error, unsupported}, zev_store:create(S, library_member, #{})),
        ?assertEqual({ok, []}, zev_store:all(Db, library_member))
    after zev_store:close(Db) end.

reader(Db, Name) ->
    zev_store:scope(Db, #{library_book => #{available => true},
                          library_member => #{name => Name},
                          library_loan => {through, member}}).

loan(Book, Member, Day) ->
    #{book_id => Book, member_id => Member, due => {2026,1,Day},
      issued_at => {{2026,1,1},{9,0,0}}}.

%% Keep the actual rows and revisions of an isolated dataset. Add earlier
%% and intervening loans for another reader, including one on the same book.
reads(Db) ->
    {ok, #{id := B} = Book} = zev_store:create(Db, library_book, #{title => ~"Dune"}),
    {ok, #{id := E}} = zev_store:create(Db, library_book, #{title => ~"Emma"}),
    {ok, #{id := A}} = zev_store:create(Db, library_member, #{name => ~"Ada"}),
    {ok, First} = zev_store:create(Db, library_loan, loan(B, A, 2)),
    {ok, _} = zev_store:create(Db, library_loan, loan(B, A, 4)),
    Isolated = report(Db, Book),
    {ok, #{id := K}} = zev_store:create(Db, library_member, #{name => ~"Kim"}),
    {ok, #{id := Id} = Foreign} = zev_store:create(Db, library_loan, loan(B, K, 1)),
    {ok, _} = zev_store:create(Db, library_loan, loan(E, K, 3)),
    S = reader(Db, ~"Ada"),
    ?assertEqual(Isolated, report(S, Book)),
    ?assertEqual(not_found, zev_store:get(S, library_loan, Id)),
    ?assertEqual(not_found, zev_store:load(S, Foreign#{member_id := A}, [book])),
    ?assertEqual({ok, []}, zev_store:all(S, library_loan, #{where => #{member_id => K}})),
    %% An empty list matches nothing inside the scope and hides nothing more.
    ?assertEqual({ok, []}, zev_store:all(S, library_loan, #{where => [{id, in, []}]})),
    ?assertEqual({ok, #{rows => [], next => done}},
        zev_store:page(S, library_loan, #{where => [{book_id, in, []}], limit => 1})),
    ?assertEqual({ok, []}, zev_store:summarize(S, library_loan, #{where => [{id, in, []}],
        group_by => book_id, select => #{title => {related, book, title}, total => count}})),
    ?assertEqual({ok, [Book]}, zev_store:all(S, library_book,
        #{where => [{title, eq, ~"Dune"}, {loans, none, [{id, in, []}]}]})),
    {ok, Mixed} = zev_store:load(Db, Book, [loans]),
    ?assertEqual({ok, Book}, zev_store:load(S, Mixed, [])),
    ?assertEqual(zev_store:load(S, Book, [loans]), zev_store:load(S, Mixed, [loans])),
    {ok, #{next := FromKim}} = zev_store:page(reader(Db, ~"Kim"), library_loan,
        #{order_by => [{due, asc}], limit => 1}),
    ?assertMatch({ok, #{rows := [First]}}, zev_store:page(S, FromKim)),
    View = zev_store:snapshot(S, fun(V) ->
        ?assertEqual(Isolated, report(V, Book)),
        ?assertEqual({error, read_only}, zev_store:delete(V, First)),
        ?assertEqual({error, read_only}, zev_store:create(V, library_member, #{})),
        ?assertEqual({error, read_only}, zev_store:save_all(V, [zev_model:change(First, #{})])),
        V
    end),
    ?assertEqual({error, invalid_transaction}, zev_store:all(View, library_loan)).

report(S, Book) ->
    Ordered = #{order_by => [{due, asc}], limit => 1},
    {ok, #{rows := [First], next := Next}} = zev_store:page(S, library_loan, Ordered),
    {ok, #{rows := [Last], next := done}} = zev_store:page(S, Next),
    {ok, [First]} = zev_store:all(S, library_loan, Ordered),
    {ok, Books} = zev_store:all(S, library_book, #{include => [loans]}),
    {ok, Loaded} = zev_store:load(S, Book, [loans]),
    {ok, Unread} = zev_store:all(S, library_book, #{where => [{loans, none, []}]}),
    {ok, Shared} = zev_store:all(S, library_loan, #{
        where => [{book, any, [{loans, any, #{due => {2026,1,1}}}]}]}),
    {ok, Summary} = zev_store:summarize(S, library_loan, #{group_by => book_id,
        select => #{title => {related, book, title}, total => count, earliest => {min, due}}}),
    {First, Last, Books, Loaded, Unread, Shared, Summary}.

related_columns(Db) ->
    {ok, #{id := B}} = zev_store:create(Db, library_book, #{title => ~"Dune"}),
    {ok, #{id := A}} = zev_store:create(Db, library_member, #{name => ~"Ada"}),
    {ok, #{id := Id}} = zev_store:create(Db, library_loan, loan(B, A, 2)),
    %% Independent rules allow the loan but hide the referenced member.
    S = zev_store:scope(Db, #{library_loan => #{book_id => B},
                              library_member => #{name => ~"Private name"}}),
    ?assertMatch({ok, [#{member := null}]}, zev_store:all(S, library_loan, #{include => [member]})),
    Q = #{group_by => member_id, select => #{name => {related, member, name}, total => count}},
    {ok, #{repeated := [#{calls := 2}]} = Trace} = zev_inspect:trace(S, #{sql => true}, fun(Store) ->
        [?assertEqual({ok, [#{member_id => A, name => null, total => 1}]},
                      zev_store:summarize(Store, library_loan, Q)) || _ <- [1,2]],
        ok
    end),
    ?assertEqual(nomatch, binary:match(term_to_binary(Trace), ~"Private name")),
    OnlyLoans = zev_store:scope(Db, #{library_loan => #{book_id => B}}),
    ?assertEqual({error, invalid_query}, zev_store:summarize(OnlyLoans, library_loan, Q)),
    ?assertEqual({ok, []}, zev_store:summarize(S, library_loan, Q#{where => #{book_id => B+1}})),
    ?assertEqual({error, invalid_query}, zev_store:summarize(S, library_loan,
        Q#{where => [{id, in, lists:seq(1,32765)}]})),
    Reader = #{library_loan => {through, member}, ?MODULE => {through, loan}},
    Ada = zev_store:scope(Db, Reader#{library_member => #{name => ~"Ada"}}),
    Kim = zev_store:scope(Db, Reader#{library_member => #{name => ~"Kim"}}),
    {ok, Reminder} = zev_store:create(Ada, ?MODULE, #{loan_id => Id}),
    ?assertEqual({error, conflict}, zev_store:update(Ada, Reminder, #{loan_id => null})),
    ?assertEqual({error, conflict}, zev_store:create(Kim, ?MODULE, #{loan_id => Id})),
    ?assertEqual({ok, []}, zev_store:all(Kim, ?MODULE)),
    ByLoan = #{group_by => loan_id, select => #{due => {related, loan, due}}},
    ?assertMatch({ok, [#{due := {2026,1,2}}]}, zev_store:summarize(Ada, ?MODULE, ByLoan)).

writes(Db) ->
    S = reader(Db, ~"Ada"),
    {ok, #{id := B}} = zev_store:create(S, library_book, #{title => ~"Dune"}),
    {ok, #{id := A, name := ~"Ada"}} = zev_store:create(S, library_member, #{}),
    {ok, #{id := Another}} = zev_store:create(S, library_member, #{name => ~"Ada"}),
    {ok, #{id := K} = Kim} = zev_store:create(Db, library_member, #{name => ~"Kim"}),
    ?assertEqual({error, forbidden}, zev_store:create(S, library_member, #{name => ~"Kim"})),
    ?assertEqual({error, conflict}, zev_store:create(S, library_loan, loan(B, K, 1))),
    ?assertEqual({error, conflict}, zev_store:create(S, library_loan, loan(B, K+1, 1))),
    {ok, Foreign} = zev_store:create(Db, library_loan, loan(B, K, 1)),
    Forged = Foreign#{member_id := A},
    ?assertEqual({error, conflict}, zev_store:update(S, Forged, #{member_id => A})),
    ?assertEqual({error, conflict}, zev_store:delete(S, Forged)),
    ?assertEqual({error, conflict}, zev_store:update(S, Kim#{name := ~"Ada"}, #{})),
    {ok, Own} = zev_store:create(S, library_loan, loan(B, A, 2)),
    ?assertEqual({error, conflict}, zev_store:update(S, Own, #{member_id => K})),
    {ok, Moved} = zev_store:update(S, Own, #{member_id => Another}),
    ?assertEqual({error, conflict}, zev_store:delete(S, Own)),
    Edit = zev_model:change(Moved, #{due => {2026,1,4}}),
    Bad = zev_model:change(Forged, #{}),
    ok = zev_store:transaction(S, fun(Tx) ->
        ?assertEqual({error, {change, 2, conflict}}, zev_store:save_all(Tx, [Edit, Bad])),
        ?assertEqual({error, {change, 2, conflict}}, zev_store:save_all(Tx, [Edit, Edit])),
        ok
    end),
    ?assertEqual({ok, [Foreign, Moved]}, zev_store:all(Db, library_loan)),
    ?assertEqual({ok, Kim}, zev_store:get(Db, library_member, K)),
    {ok, [Saved, Added]} = zev_store:save_all(S, [Edit, zev_model:change(library_loan, loan(B,A,5))]),
    aborted = zev_store:transaction(S, fun(Tx) ->
        ok = zev_store:delete(Tx, Saved),
        aborted
    end),
    ok = zev_store:delete(S, Saved),
    ?assertEqual({ok, [Added]}, zev_store:all(S, library_loan)).

forms(Db) ->
    {ok, #{id := Book}} = zev_store:create(Db, library_book, #{title => ~"Dune"}),
    [A,K] = [begin
        {ok, #{id := Id}} = zev_store:create(Db, library_member, #{name => Name}),
        Id
    end || Name <- [~"Ada", ~"Kim"]],
    Loans = fun(Id) -> zev_store:scope(Db, #{library_loan => #{member_id => Id}}) end,
    S = Loans(A),
    {New, #{queries := 0}} = zev_inspect:trace(S, fun(Store) -> zev_store:new(Store, library_loan) end),
    ?assertEqual(#{'__meta__' => #{model => library_loan, state => new},
                   book_id => null, member_id => A, due => null, returned => null, issued_at => null}, New),
    ?assertMatch(#{available := true}, zev_store:new(Db, library_book)),
    Bind = fun(Source, Fields) -> zev_model_form:bind(Source, [book_id, due, issued_at], Fields) end,
    ?assertEqual(#{book_id => <<>>, due => <<>>, issued_at => <<>>}, maps:get(values, Bind(New, #{}))),
    Fields = #{~"book_id" => integer_to_binary(Book), ~"due" => ~"2026-01-04",
               ~"member_id" => integer_to_binary(K)},
    ?assertMatch(#{original := new, errors := #{issued_at := required}}, Bind(New, Fields)),
    Params = Fields#{~"issued_at" => ~"2026-01-01T09:00:00Z"},
    Invalid = Bind(New, Params#{~"due" := ~"Friday"}),
    ?assertMatch(#{errors := #{due := invalid_type}, values := #{due := ~"Friday"}}, Invalid),
    ?assertEqual({error, {validation, #{due => invalid_type}}}, zev_store:save(S, Invalid#{errors := #{}})),
    Form = Bind(New, Params),
    ?assertEqual(#{}, maps:get(errors, Form)),
    ?assertEqual({error, forbidden}, zev_store:save(Loans(K), Form)),
    ?assertEqual({error, forbidden}, zev_store:save(S, zev_model:change(New, loan(Book, K, 3)))),
    ?assertEqual({error, {change, 2, forbidden}},
                 zev_store:save_all(S, [Form, Bind(zev_store:new(Loans(K), library_loan), Params)])),
    ?assertEqual({ok, []}, zev_store:all(Db, library_loan)),
    {ok, #{member_id := A} = Saved} = zev_store:save(S, Form),
    ?assertError(invalid_record, zev_model:change(Saved#{'__meta__' := #{model => library_loan}}, #{})),
    ?assertError(invalid_record, zev_model:change(Saved#{'__meta__' := maps:get('__meta__', New)}, #{})),
    ?assertEqual({error, forbidden}, zev_store:update(S, Saved, #{member_id => K})),
    ?assertEqual({ok, [Saved]}, zev_store:all(Db, library_loan)).
