-module(zev_store_tests).
-export([schema/0, race_and_restart/1]).
-include_lib("eunit/include/eunit.hrl").

portable_test_() ->
    [{atom_to_list(A) ++ " " ++ atom_to_list(Name),
        {timeout, 20, fun() -> with_database(A, fun(Open) -> with_store(Open, Test) end) end}}
        || A <- [zev_memory | databases()],
           {Name, Test} <- [{lending, fun lending/1}, {changes, fun changes/1},
                           {receipts, fun receipts/1}, {receipt_rollback, fun receipt_rollback/1},
                           {book_form, fun book_form/1},
                           {save_all, fun save_all/1}, {batch_errors, fun batch_errors/1},
                           {loan_dates, fun loan_dates/1}, {timestamps, fun timestamps/1},
                           {queries, fun queries/1}, {empty_in, fun empty_in/1},
                           {search, fun search/1}, {transactions, fun transactions/1},
                           {snapshot, fun snapshot/1}, {read_only, fun read_only/1},
                           {snapshot_lifetime, fun snapshot_lifetime/1},
                           {snapshot_owner_exit, fun snapshot_owner_exit/1},
                           {book_pages, fun book_pages/1}, {loan_pages, fun loan_pages/1},
                           {member_loans, fun member_loans/1},
                           {closure, fun closure/1},
                           {catalog_numbers, fun catalog_numbers/1},
                           {stale_backfill, fun stale_backfill/1},
                           {backfill_collision, fun backfill_collision/1},
                           {backfill_validation, fun backfill_validation/1},
                           {borrower_report, fun borrower_report/1}, {book_counts, fun book_counts/1},
                           {handled_constraint, fun handled_constraint/1},
                           {owner_exit, fun owner_exit/1}, {batch, fun batch/1},
                           {unknown_model, fun unknown_model/1}]].

durable_test_() ->
    [{atom_to_list(A) ++ " " ++ atom_to_list(Name),
        {timeout, 20, fun() -> with_database(A, Test) end}}
        || A <- databases(),
           {Name, Test} <- [{evolve_library, fun evolve_library/1},
                           {index_upgrade, fun index_upgrade/1},
                           {receipt_recovery, fun receipt_recovery/1}, {slow_delivery, fun slow_delivery/1},
                           {backfill_race, fun backfill_race/1},
                           {backfill_recovery, fun backfill_recovery/1},
                           {legacy_loan, fun legacy_loan/1}, {stale_return, fun stale_return/1},
                           {stale_book_form, fun stale_book_form/1},
                           {scoped_writers, fun scoped_writers/1},
                           {readers_in_common, fun readers_in_common/1},
                           {native_report, fun native_report/1},
                           {stale_batch, fun stale_batch/1},
                           {return_during_closure, fun return_during_closure/1},
                           {returns_between_pages, fun returns_between_pages/1},
                           {race_and_restart, fun race_and_restart/1}]].

databases() ->
    [zev_sqlite] ++ [zev_postgres || zev_pg_test:enabled()] ++
        [zev_libsql || os:getenv("ZEV_TEST_LIBSQL_PORT") =/= false].

%% Each test can reopen its own database, even from two connections at once.
with_database(zev_memory, Test) ->
    Test(fun(Models) -> zev_store:open(zev_memory, ":memory:", Models) end);
with_database(zev_sqlite, Test) ->
    File = new_path(),
    try Test(opener(zev_sqlite, File))
    after file:delete(File) end;
with_database(zev_libsql, Test) ->
    Test(opener(zev_libsql, zev_libsql_fixture:options()));
with_database(zev_postgres, Test) ->
    zev_pg_test:with_schema(fun(Options) ->
        Test(opener(zev_postgres, Options))
    end).

opener(Adapter, Options) ->
    fun
        ({lose_reply, When}) ->
            zev_store:open(zev_lost_reply, {Adapter, Options, When}, library:models());
        (Schemas) when is_map(Schemas) -> zev_connection:open(Adapter, Options, Schemas);
        (Models) -> zev_store:open(Adapter, Options, Models)
    end.

with_connection(Open, Models, Test) ->
    {ok, Store} = Open(Models),
    try Test(Store)
    after ok = zev_store:close(Store) end.

loan_indexes() ->
    [{index, loans, #{on => [due, id], where => #{returned => null}}},
     {index, loans, #{on => [member_id, due], where => #{returned => null}}}].

with_store(Open, Test) ->
    with_connection(Open, library:models(), fun(Store) ->
        {ok, Steps} = zev_store:plan(Store),
        ?assertEqual([{create, books}, {create, loans}, {create, members},
                      {create, receipts}, {create, zev_backfills}] ++ loan_indexes(), Steps),
        ?assertEqual({error, {migration_required, Steps}}, zev_store:all(Store, library_book)),
        ok = zev_store:migrate(Store),
        ?assertEqual({ok, []}, zev_store:plan(Store)),
        Test(Store)
    end).

seed(Store) ->
    {ok, Book} = zev_store:create(Store, library_book, #{title => ~"Dune"}),
    {ok, Member} = zev_store:create(Store, library_member, #{name => ~"Ada"}),
    {Book, Member}.

lending(S) ->
    {#{id := B} = Original, #{id := M} = Member} = seed(S),
    ?assertNot(maps:is_key(loans, Original)),
    ?assertMatch({ok, #{loans := []}}, zev_store:load(S, Original, [loans])),
    ?assertEqual({error, reference}, library:checkout(S, B, M+1, {2024,2,29})),
    ?assertEqual({ok, Original}, zev_store:get(S, library_book, B)),
    {ok, #{id := L} = Loan} = library:checkout(S, B, M, {2024,2,29}, {{2024,2,1},{12,0,0}}),
    ?assertEqual({error, already_borrowed}, library:checkout(S, B, M, {2024,3,5})),
    ?assertEqual({error, reference}, zev_store:delete(S, Member)),
    ?assertEqual({ok, []}, library:overdue(S, {2024,2,29})),
    ?assertMatch({ok, [#{member := Member, book := #{title := ~"Dune", available := false}}]},
        library:overdue(S, {2024,3,1})),
    ?assertEqual({ok, Member#{loans => [Loan]}}, zev_store:load(S, Member, [loans])),
    {ok, #{id := M2}} = zev_store:create(S, library_member, #{name => ~"Kim"}),
    {ok, _} = zev_store:update(S, Loan, #{member_id => M2}),
    ?assertMatch({ok, [#{loans := []}, #{loans := [#{id := L}]}]},
        zev_store:all(S, library_member, #{include => [loans]})),
    ?assertEqual({error, return_date_required}, library:checkin(S, L, null)),
    ?assertMatch({ok, #{available := true}}, library:checkin(S, L, {2024,3,2})),
    ?assertEqual({error, already_returned}, library:checkin(S, L, {2024,3,2})),
    ?assertEqual({ok, []}, library:overdue(S, {2024,3,3})).

receipts(S) ->
    {#{id := B}, #{id := M}} = seed(S),
    At = {{2024,2,29},{23,59,59}},
    Due = {2024,3,14},
    {ok, #{id := Id}} = library:checkout(S, B, M, Due, At),
    {ok, 1} = library:extend_due_date(S, Due, {2024,3,15}),
    Expected = #{loan_id => Id, member_id => M, book_id => B, due => Due},
    {ok, [Row]} = zev_store:all(S, library_receipt),
    ?assertEqual({error, {validation, #{due => immutable}}},
        zev_store:update(S, Row, #{due => {2024,3,15}})),
    Never = fun(_) -> error(unexpected_delivery) end,
    ?assertEqual({error, in_transaction}, zev_store:transaction(S, fun(Tx) ->
        library_receipt:deliver(Tx, At, Never)
    end)),
    ?assertEqual({error, offline}, library_receipt:deliver(S, At, fun(Message) ->
        Expected = Message,
        {error, offline}
    end)),
    ?assertEqual(idle, library_receipt:deliver(S, {{2024,3,1},{0,0,58}}, Never)),
    Retry = {{2024,3,1},{0,0,59}},
    ?assertEqual({ok, Id}, library_receipt:deliver(S, Retry, fun(Message) ->
        Expected = Message,
        %% The store is free while the application talks to the receiver.
        {ok, [_]} = zev_store:all(S, library_receipt),
        ok
    end)),
    ?assertEqual(idle, library_receipt:deliver(S, {Due,{0,0,0}}, Never)).

receipt_rollback(S) ->
    {#{id := B} = Book, #{id := M}} = seed(S),
    At = {{2024,3,1},{12,0,0}},
    %% Occupy the first loan's key to force a failure on the last write.
    {ok, Existing} = zev_store:create(S, library_receipt, #{
        loan_id => 1, member_id => M, book_id => B, due => {2024,3,14}, retry_at => At
    }),
    ?assertEqual({error, unique}, library:checkout(S, B, M, {2024,3,15}, At)),
    ?assertEqual({ok, [Book]}, zev_store:all(S, library_book)),
    ?assertEqual({ok, []}, zev_store:all(S, library_loan)),
    ?assertEqual({ok, [Existing]}, zev_store:all(S, library_receipt)).

%% The receiver accepts the receipt, then the delivering process dies.
%% Keep the receiver alive across the store restart and deduplicate by loan.
receipt_recovery(Open) ->
    Now = {{2024,3,1},{12,0,0}},
    Inbox = ets:new(inbox, [public]),
    try
        Id = with_store(Open, fun(S) ->
            {#{id := B}, #{id := M}} = seed(S),
            {ok, #{id := L}} = library:checkout(S, B, M, {2024,3,14}, Now),
            {Pid, Ref} = spawn_monitor(fun() ->
                library_receipt:deliver(S, Now, fun(Receipt) ->
                    true = ets:insert_new(Inbox, {L, Receipt}),
                    exit(self(), kill)
                end)
            end),
            receive {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(killed, Reason)
            after 2000 -> error(timeout)
            end,
            L
        end),
        with_connection(Open, library:models(), fun(S) ->
            Never = fun(_) -> error(unexpected_delivery) end,
            ?assertEqual(idle, library_receipt:deliver(S, Now, Never)),
            Retry = {{2024,3,1},{12,1,0}},
            ?assertEqual({ok, Id}, library_receipt:deliver(S, Retry, fun(Receipt) ->
                #{loan_id := Id} = Receipt,
                false = ets:insert_new(Inbox, {Id, Receipt}),
                [{Id, Receipt}] = ets:tab2list(Inbox),
                ok
            end))
        end),
        with_connection(Open, library:models(), fun(S) ->
            ?assertMatch({ok, [#{retry_at := null}]}, zev_store:all(S, library_receipt))
        end)
    after ets:delete(Inbox) end.

slow_delivery(Open) ->
    with_store(Open, fun(S) ->
        {#{id := B}, #{id := M}} = seed(S),
        Now = {{2024,3,1},{12,0,0}},
        {ok, #{id := Id}} = library:checkout(S, B, M, {2024,3,14}, Now),
        with_connection(Open, library:models(), fun(Other) ->
            %% Another worker takes over while the first is still sending.
            Slow = fun(First) ->
                ?assertEqual(idle, library_receipt:deliver(Other, Now, fun(_) -> error(early) end)),
                Retry = {{2024,3,1},{12,1,0}},
                ?assertEqual({error, offline}, library_receipt:deliver(Other, Retry,
                    fun(Second) -> First = Second, {error, offline} end)),
                ok
            end,
            ?assertEqual({error, conflict}, library_receipt:deliver(S, Now, Slow)),
            ?assertEqual({ok, Id}, library_receipt:deliver(Other, {{2024,3,1},{12,2,0}},
                fun(_) -> ok end))
        end)
    end).

loan_dates(S) ->
    {#{id := B}, #{id := M}} = seed(S),
    Day = {2024,2,29},
    At = {Day, {23,59,59}},
    Due = {2024,3,14},
    Inputs = #{book_id => B, member_id => M, due => Due},
    ?assertMatch(#{errors := #{issued_at := required}}, zev_model:change(library_loan, Inputs)),
    ?assertEqual({error, {validation, #{issued_at => required}}}, library:checkout(S, B, M, Due, null)),
    {ok, #{id := L, issued_at := At} = Loan} = library:checkout(S, B, M, Due, At),
    ?assertEqual({ok, Loan}, zev_store:get(S, library_loan, L)),
    ?assertEqual({error, {validation, #{issued_at => immutable}}},
        zev_store:update(S, Loan, #{issued_at => null})),
    ?assertEqual({error, {validation, #{issued_at => immutable, returned => before_checkout}}},
        zev_store:update(S, Loan, #{issued_at => {{2024,3,1},{0,0,0}}, returned => Day})),
    Early = {2024,2,28},
    Preview = zev_model:change(Loan, #{returned => Early}),
    Errors = #{returned => before_checkout},
    ?assertEqual(Errors, maps:get(errors, Preview)),
    ?assertEqual({error, {validation, Errors}}, zev_store:save(S, Preview#{errors := #{}})),
    ?assertEqual({error, {validation, Errors}}, library:checkin(S, L, Early)),
    ?assertEqual({ok, Loan}, zev_store:get(S, library_loan, L)),
    ?assertMatch({ok, #{available := false}}, zev_store:get(S, library_book, B)),
    ?assertMatch({ok, #{available := true}}, library:checkin(S, Loan, Day)),
    ?assertMatch({ok, #{issued_at := At, returned := Day}}, zev_store:get(S, library_loan, L)).

timestamps(S) ->
    {#{id := B}, #{id := M}} = seed(S),
    Day = {2024,1,1},
    Inputs = #{book_id => B, member_id => M, due => Day},
    Earliest = {{1,1,1},{0,0,0}},
    Latest = {{9999,12,31},{23,59,59}},
    Middle = {{1999,12,31},{23,59,59}},
    [begin
        {ok, #{issued_at := At}} = zev_store:create(S, library_loan, Inputs#{issued_at => At})
    end || At <- [Latest, Earliest, Middle]],
    {ok, Rows} = zev_store:all(S, library_loan, #{order_by => [{issued_at, asc}]}),
    ?assertEqual([Earliest, Middle, Latest], [At || #{issued_at := At} <- Rows]),
    ?assertMatch({ok, [#{issued_at := Middle}]}, zev_store:all(S, library_loan,
        #{where => [{issued_at, gt, Earliest}, {issued_at, in, [Earliest, Middle]}]})),
    [?assertMatch(#{errors := #{issued_at := invalid_type}},
        zev_model:change(library_loan, Inputs#{issued_at => V}))
        || V <- [Day, {{2023,2,29},{0,0,0}}, {Day,{24,0,0}}, {Day,{1,60,0}},
                 {Day,{0,0,60}}, {Day,{0,0,-1}}, {Day,{0,0,1.5}}, ~"2024-01-01"]].

changes(S) ->
    Form = zev_model:change(library_book, #{published => {2023,2,29}, id => 99}),
    Errors = #{published => invalid_type, title => required, id => unknown},
    ?assertMatch(#{errors := Errors, submitted := #{id := 99}}, Form),
    ?assertEqual({error, {validation, Errors}}, zev_store:save(S, Form#{errors => #{}})),
    ?assertEqual({error, {validation, #{title => blank}}},
        zev_store:create(S, library_book, #{title => ~"   "})),
    ?assertMatch({error, {validation, #{title := invalid_type}}},
        zev_store:create(S, library_book, #{title => <<255>>})),
    Inputs = #{title => ~"雪", catalog_number => ~"1", published => {2024,2,29}},
    {ok, #{available := true, id := Id} = Book} = zev_store:save(S, zev_model:change(library_book, Inputs)),
    ?assertEqual({error, unique}, zev_store:create(S, library_book, Inputs)),
    Edit = zev_model:change(Book, #{title => ~"雪", published => null}),
    ?assertEqual(#{published => null}, maps:get(changes, Edit)),
    {ok, #{published := null, catalog_number := ~"1"} = Changed} = zev_store:save(S, Edit),
    ?assertEqual({error, conflict}, zev_store:save(S, Edit)),
    ?assertEqual({error, conflict}, zev_store:delete(S, Book)),
    ok = zev_store:delete(S, Changed),
    ?assertEqual(not_found, zev_store:get(S, library_book, Id)),
    {ok, #{id := NextId}} = zev_store:create(S, library_book, Inputs),
    ?assertNotEqual(Id, NextId),
    ?assertEqual(not_found, library:checkout(S, Id, 1, {2026,12,31})),
    ?assertEqual({error, conflict}, zev_store:delete(S, Changed)).

book_form(S) ->
    Params = #{~"title" => ~"Dune", ~"published" => ~"1965-02-29",
               ~"available" => ~"false", ~"catalog_number" => ~"A1", ~"id" => ~"99"},
    Invalid = library:book_form(library_book, Params),
    ?assertEqual(#{title => ~"Dune", published => ~"1965-02-29"}, maps:get(values, Invalid)),
    ?assertEqual(#{published => invalid_type}, maps:get(errors, Invalid)),
    ?assertEqual({error, {validation, #{published => invalid_type}}},
                 zev_store:save(S, Invalid#{errors := #{}})),
    Corrected = library:book_form(library_book, Params#{~"published" := ~"1965-08-01"}),
    ?assertEqual(#{title => ~"Dune", published => {1965,8,1}}, maps:get(submitted, Corrected)),
    {ok, #{available := true, catalog_number := null} = Book} = zev_store:save(S, Corrected),
    Edit = library:book_form(Book, #{~"title" => ~"Dune (first edition)", published => ~""}),
    ?assertEqual(#{title => ~"Dune (first edition)", published => ~"1965-08-01"}, maps:get(values, Edit)),
    {ok, #{published := {1965,8,1}} = Updated} = zev_store:save(S, Edit),
    Malformed = library:book_form(Updated, #{~"published" => {1969,1,1}}),
    ?assertEqual({error, {validation, #{published => invalid_type}}},
                 zev_store:save(S, Malformed#{errors := #{}})),
    Clear = library:book_form(Updated, #{~"published" => ~""}),
    ?assertMatch({ok, #{title := ~"Dune (first edition)", published := null}},
                 zev_store:save(S, Clear)).

save_all(S) ->
    ?assertEqual({ok, []}, zev_store:save_all(S, [])),
    New = [zev_model:change(library_book, #{title => T}) || T <- [~"Emma", ~"Dune"]],
    {ok, [Emma, Dune]} = zev_store:save_all(S, New),
    Date = {1965,8,1},
    Edit = zev_model:change(Dune, #{published => Date}),
    Changes = [Edit#{changes := #{}}, zev_model:change(library_book, #{title => ~"It"}),
               zev_model:change(Emma, #{catalog_number => ~"A"})],
    {ok, [Published, Added, Numbered]} = zev_store:save_all(S, Changes),
    ?assertMatch(#{title := ~"Dune", published := Date}, Published),
    ?assertMatch(#{title := ~"It", available := true}, Added),
    ?assertMatch(#{title := ~"Emma", catalog_number := ~"A"}, Numbered),
    ?assertEqual({ok, [Numbered, Published, Added]}, zev_store:all(S, library_book)),
    ?assertNotEqual(maps:get('__meta__', Published), maps:get('__meta__', Numbered)),
    [?assertEqual({error, conflict}, zev_store:delete(S, Old)) || Old <- [Emma, Dune]].

batch_errors(S) ->
    Book = zev_model:change(library_book, #{title => ~"Dune", catalog_number => ~"A"}),
    Blank = zev_model:change(library_book, #{title => ~" "}),
    Member = zev_model:change(library_member, #{name => ~"Kim"}),
    %% Revalidate every submission before the duplicate can reach the database.
    ?assertEqual({error, {change, 3, {validation, #{title => blank}}}},
        zev_store:save_all(S, [Book, Book, Blank#{errors := #{}}])),
    ?assertEqual({error, {change, 2, invalid_change}}, zev_store:save_all(S, [Book, Member])),
    {ok, [Before, After]} = zev_store:transaction(S, fun(Tx) ->
        {ok, A} = zev_store:create(Tx, library_member, #{name => ~"Ada"}),
        ?assertEqual({error, {change, 2, unique}}, zev_store:save_all(Tx, [Book, Book])),
        {ok, B} = zev_store:save(Tx, Member),
        {ok, [A, B]}
    end),
    ?assertEqual({ok, [Before, After]}, zev_store:all(S, library_member)),
    ?assertEqual({ok, []}, zev_store:all(S, library_book)).

%% Every function that can name a model, by argument, row, change or page
%% continuation. The model `nope` is not in the store's list.
model_calls() ->
    Row = #{id => 1, name => ~"Ada", '__meta__' => #{model => nope, revision => ~"r"}},
    New = #{model => nope, original => new, submitted => #{}, changes => #{}, errors => #{}},
    Edit = New#{original := Row},
    Member = zev_model:change(library_member, #{name => ~"Ada"}),
    [{{new, 2}, fun(S) -> zev_store:new(S, nope) end},
     {{create, 3}, fun(S) -> zev_store:create(S, nope, #{}) end},
     {{update, 3}, fun(S) -> zev_store:update(S, Row, #{name => ~"Kim"}) end},
     {{save, 2}, fun(S) -> zev_store:save(S, New) end},
     {{save, 2}, fun(S) -> zev_store:save(S, Edit) end},
     {{save_all, 2}, fun(S) -> zev_store:save_all(S, [New]) end},
     {{save_all, 2}, fun(S) -> zev_store:save_all(S, [Member, Edit]) end},
     {{delete, 2}, fun(S) -> zev_store:delete(S, Row) end},
     {{get, 3}, fun(S) -> zev_store:get(S, nope, 1) end},
     {{all, 2}, fun(S) -> zev_store:all(S, nope) end},
     {{all, 3}, fun(S) -> zev_store:all(S, nope, #{limit => 1}) end},
     {{page, 3}, fun(S) -> zev_store:page(S, nope, #{limit => 1}) end},
     {{page, 2}, fun(S) -> zev_store:page(S, {page, nope, #{limit => 1}, #{id => 1}}) end},
     {{summarize, 3}, fun(S) ->
         zev_store:summarize(S, nope, #{group_by => id, select => #{total => count}})
      end},
     {{load, 3}, fun(S) -> zev_store:load(S, Row, []) end},
     {{scope, 2}, fun(S) -> zev_store:scope(S, #{nope => #{name => ~"Ada"}}) end}].

%% A function added to zev_store must join the table or this list.
model_calls_cover_exports_test() ->
    Other = [{open, 2}, {open, 3}, {close, 1}, {temporary, 2}, {temporary, 3}, {plan, 1},
             {migrate, 1}, {transaction, 2}, {snapshot, 2}, {maintenance, 3}, {schema, 2},
             {module_info, 0}, {module_info, 1}],
    Covered = lists:usort([Function || {Function, _} <- model_calls()]),
    ?assertEqual(lists:sort(zev_store:module_info(exports)), lists:sort(Covered ++ Other)).

%% The failure names the model. Neither the reason nor a stack frame's
%% arguments may carry the store's schemas.
unknown_model(Call, Handle) ->
    try Call(Handle) of
        Result -> error({returned, Result})
    catch error:Reason:Stack ->
        ?assertEqual({unknown_model, nope}, Reason),
        ?assertEqual([], [Frame || {_, _, Args, _} = Frame <- Stack, is_list(Args)])
    end.

unknown_model(S) ->
    Scoped = zev_store:scope(S, #{library_member => #{name => ~"Ada"}}),
    %% A second scope is refused before its rules are read.
    Calls = fun(Handle) ->
        [Call || {Name, Call} <- model_calls(),
                 Name =/= {scope, 2} orelse element(1, element(1, Handle)) =/= scoped]
    end,
    Check = fun(Handle) -> [unknown_model(Call, Handle) || Call <- Calls(Handle)], ok end,
    ok = Check(S),
    ok = Check(Scoped),
    ?assertError({unknown_model, library_book}, zev_store:all(Scoped, library_book)),
    [begin
        ?assertEqual(ok, zev_store:transaction(Store, Check)),
        ?assertEqual(ok, zev_store:snapshot(Store, Check)),
        %% Nothing was written, inside or outside a transaction.
        ?assertEqual({ok, []}, zev_store:all(S, library_member)),
        %% An uncaught failure rolls the transaction back and frees the connection.
        ?assertError({unknown_model, nope}, zev_store:transaction(Store, fun(Tx) ->
            {ok, _} = zev_store:create(Tx, library_member, #{name => ~"Ada"}),
            zev_store:all(Tx, nope)
        end)),
        ?assertError({unknown_model, nope}, zev_store:snapshot(Store, fun(View) ->
            zev_store:get(View, nope, 1)
        end)),
        ?assertEqual({ok, []}, zev_store:all(S, library_member))
     end || Store <- [S, Scoped], supports_scope(Store)],
    ?assertMatch({ok, #{name := ~"Ada"}}, zev_store:create(S, library_member, #{name => ~"Ada"})).

%% The memory adapter rejects scoped work, so it cannot open a transaction.
supports_scope({{scoped, _}, _, _} = Scoped) ->
    zev_store:all(Scoped, library_member) =/= {error, unsupported};
supports_scope(_) -> true.

search(S) ->
    {ok, A} = zev_store:create(S, library_book, #{title => ~"100%_雪"}),
    {ok, B} = zev_store:create(S, library_book, #{title => ~"Other", catalog_number => ~"a%_雪b"}),
    {ok, _} = zev_store:create(S, library_book, #{title => ~"other"}),
    Search = #{fields => [title, catalog_number], text => ~"%_雪"},
    Query = #{search => Search, limit => 1},
    {ok, #{rows := [A], next := Next}} = zev_store:page(S, library_book, Query),
    {ok, #{rows := [B], next := done}} = zev_store:page(S, Next),
    {ok, [B]} = zev_store:all(S, library_book, Query#{where => [{id, gt, maps:get(id, A)}]}),
    {ok, [B]} = zev_store:all(S, library_book, #{search => Search#{text => ~"Other"}}),
    {ok, [_, _, _]} = zev_store:all(S, library_book, #{search => Search#{text => <<>>}}),
    [begin
        {error, invalid_query} = zev_store:all(S, library_book, #{search => Invalid})
    end || Invalid <- [Search#{fields => [id]}, Search#{fields => [available]},
                       Search#{fields => []}, Search#{text => <<0>>}, #{}, false]],
    ok.

queries(S) ->
    Odd = ~"x' OR 1=1 --",
    [begin
        {ok, _} = zev_store:create(S, library_book, #{title => T, published => D})
    end || {T,D} <- [{~"a",null}, {Odd,{1980,2,1}}, {~"b",{1980,2,1}}, {~"c",{2000,1,1}}]],
    Titles = fun(Q) ->
        {ok, Rows} = zev_store:all(S, library_book, Q),
        [T || #{title := T} <- Rows]
    end,
    ?assertEqual([Odd], Titles(#{where => #{title => Odd}})),
    ?assertEqual([Odd, ~"b"], Titles(#{where => [{available, in, [true]},
        {published, in, [{1980,2,1}]}, {title, in, [Odd, Odd, ~"b"]}]})),
    ?assertEqual([~"c", Odd, ~"b", ~"a"], Titles(#{order_by => [{published, desc}]})),
    ?assertEqual([~"b"], Titles(#{where => [{title, in, [~"a",~"b",~"c"]},
        {published, gte, {1980,1,1}}], order_by => [{title, asc}], limit => 1})),
    ?assertEqual([Odd,~"b"], Titles(#{where => [{published, ne, null}, {published, lte, {1999,1,1}}]})),
    %% As in SQL, a comparison with a value skips the undated book. Read it separately.
    ?assertEqual([~"c"], Titles(#{where => [{published, ne, {1980,2,1}}]})),
    ?assertEqual([~"a"], Titles(#{where => [{published, eq, null}]})),
    [?assertEqual({error, invalid_query}, zev_store:all(S, library_book, Invalid))
        || Invalid <- [#{where => #{other => 1}}, #{where => [{id,in,1}]},
            #{where => [{id,not_in,[]}]}, #{where => [{published,lt,null}]},
            #{where => [{published,in,[null]}]},
            #{where => #{available => 1}}, #{include => [invalid]}, #{order_by => [{title, bad}]},
            #{order_by => [{title, asc}, {title, desc}]}, #{limit => 0}, #{wher => []}]].

%% A list built by the application can be empty. No row is in it.
empty_in(S) ->
    {_, #{id := M} = Ada} = seed(S),
    {ok, Kim} = zev_store:create(S, library_member, #{name => ~"Kim"}),
    lend(S, ~"Emma", M, {2024,1,10}),
    None = [{id, in, []}],
    ?assertEqual({ok, []}, zev_store:all(S, library_book, #{where => None})),
    ?assertEqual({ok, []}, zev_store:all(S, library_book,
        #{where => [{available, eq, true}, {title, in, []}], include => [loans], limit => 1})),
    ?assertEqual({ok, #{rows => [], next => done}}, zev_store:page(S, library_book,
        #{where => None, order_by => [{title, asc}], limit => 1})),
    ?assertEqual({ok, []}, zev_store:summarize(S, library_loan,
        #{where => [{book_id, in, []}], group_by => member_id, select => #{books => count}})),
    Members = fun(Where) -> zev_store:all(S, library_member, #{where => Where}) end,
    ?assertEqual({ok, []}, Members([{loans, any, None}])),
    ?assertEqual({ok, [Ada, Kim]}, Members([{loans, none, None}])),
    ?assertEqual({ok, []}, zev_store:transaction(S, fun(Tx) ->
        zev_store:all(Tx, library_loan, #{where => [{due, in, []}]})
    end)).

%% The same rule has to reach each database as valid SQL without a value.
empty_in_sql_test() ->
    Spec = #{table => books, fields => #{title => #{type => text}}},
    Op = {select, [{title, in, []}, {id, in, [1]}], [{id, asc}], infinity},
    [begin
        {ok, {SQL, Args}} = zev_sql:execute(Dialect, Spec, Op,
            fun(_, SQL, Args) -> {ok, {iolist_to_binary(SQL), Args}} end),
        ?assertNotEqual(nomatch, binary:match(SQL, ~"WHERE 1 = 0 AND ")),
        ?assertEqual(Expected, Args)
    end || {Dialect, Expected} <- [{sqlite, [1]}, {libsql, [1]}, {postgres, [[1]]}]].

predicate_budget_test() ->
    with_store(fun(M) -> zev_store:open(":memory:", M) end, fun(S) ->
        Full = lists:duplicate(128, {id, ne, null}),
        Query = #{where => Full},
        ?assertEqual({ok, []}, zev_store:all(S, library_book, Query)),
        ?assertEqual({error, invalid_query}, zev_store:all(S, library_book,
            #{where => [{id, ne, 1} | Full]})),
        ?assertEqual({error, invalid_query}, zev_store:all(S, library_book,
            Query#{search => #{fields => [title], text => ~"test"}})),
        ?assertEqual({error, invalid_query}, zev_store:all(S, library_member,
            #{where => [{loans, any, Full}]})),
        ?assertEqual({error, invalid_query}, zev_store:page(S, library_book, Query#{limit => 1})),
        ?assertMatch({ok, _}, zev_store:page(S, library_book, #{where => tl(Full), limit => 1})),
        Sorted = #{limit => 1, order_by => [{title, asc}]},
        OverBudget = lists:nthtail(3, Full),
        ?assertEqual({error, invalid_query}, zev_store:page(S, library_book, Sorted#{where => OverBudget})),
        ?assertMatch({ok, _}, zev_store:page(S, library_book, Sorted#{where => tl(OverBudget)})),
        Scoped = zev_store:scope(S, #{library_book => #{available => true}}),
        ?assertEqual({error, invalid_query}, zev_store:all(Scoped, library_book, Query)),
        ?assertEqual({ok, []}, zev_store:all(Scoped, library_book, #{where => tl(Full)})),
        ?assertEqual({error, invalid_query}, zev_store:summarize(S, library_book,
            #{where => [{id, ne, 1} | Full], group_by => id, select => #{total => count}})),
        ?assertEqual({ok, []}, zev_store:all(S, library_book, #{where => [{id, in, lists:seq(1, 256)}]}))
    end).

page_validation_test() ->
    with_store(fun(M) -> zev_store:open(":memory:", M) end, fun(S) ->
        Page = fun(Q) -> zev_store:page(S, library_book, Q) end,
        Q = #{limit => 1},
        ?assertEqual({ok, #{rows => [], next => done}}, Page(Q)),
        %% A limit alone fits here, but adding the next ID would exceed SQLite's limit.
        Ids = lists:seq(1, 32765),
        ?assertEqual({error, invalid_query}, Page(Q#{where => [{id, in, Ids}]})),
        ?assertEqual({error, invalid_query}, Page(Q#{order_by => [{title, asc}],
                                                     where => [{id, in, tl(Ids)}]})),
        [?assertEqual({error, invalid_query}, Page(Bad)) || Bad <-
            [#{}, Q#{limit := 0}, Q#{limit := infinity}, Q#{limit := 9223372036854775807},
             Q#{order_by => [{unknown, asc}]}, Q#{include => [unknown]},
             Q#{where => [{seek, [{id, asc}], #{id => 1}}]},
             Q#{where => [{id, in, [1 | bad]}]}, Q#{order_by => [{id, asc} | bad]}]],
        [?assertEqual({error, invalid_query}, zev_store:page(S, Bad)) || Bad <-
            [done, {page, library_book, Q, #{id => 0}},
             {page, library_book, Q#{order_by => [{title,asc}]}, #{id => 1, title => null}},
             {page, library_book, Q, #{id => ~"unexpected"}}]],
        ?assertError({unknown_model, unknown}, zev_store:page(S, {page, unknown, Q, #{}}))
    end).

book_pages(S) ->
    Day = {1980,2,1},
    [begin
        {ok, _} = zev_store:create(S, library_book, #{title => T, published => D})
    end || {T, D} <- [{~"a",null}, {~"b",Day}, {~"a",Day},
                       {~"b",null}, {~"a",{2000,1,1}}, {~"a",null}]],
    [begin
        Query = #{order_by => Order},
        {ok, Expected} = zev_store:all(S, library_book, Query),
        {ok, #{rows := [A,B], next := N1}} = zev_store:page(S, library_book, Query#{limit => 2}),
        {ok, #{rows := [C,D], next := N2}} = zev_store:page(S, N1),
        {ok, #{rows := [E,F], next := done}} = zev_store:page(S, N2),
        ?assertEqual(Expected, [A,B,C,D,E,F])
    end || Order <- [[], [{id, desc}], [{published, asc}], [{published, desc}, {title, asc}],
                     [{title, desc}, {published, asc}, {id, desc}]]].

lend(S, Title, Member, Due) ->
    {ok, #{id := B}} = zev_store:create(S, library_book, #{title => Title}),
    {ok, #{id := Id}} = library:checkout(S, B, Member, Due, {{2024,1,1},{9,0,0}}),
    Id.

closure(S) ->
    Closed = {2024,2,29},
    Reopens = {2024,3,1},
    [?assertEqual({error, invalid_closure}, library:extend_due_date(S, From, To))
        || {From, To} <- [{Closed, Closed}, {Reopens, Closed}, {null, Reopens},
                          {{2023,2,29}, Reopens}, {Closed, {2024,2,30}}, {Closed, ~"Friday"}]],
    ?assertEqual({ok, 0}, library:extend_due_date(S, Closed, Reopens)),
    {ok, #{id := M}} = zev_store:create(S, library_member, #{name => ~"Ada"}),
    A = lend(S, ~"Emma", M, Closed),
    B = lend(S, ~"Dune", M, Closed),
    C = lend(S, ~"It", M, Closed),
    lend(S, ~"Rebecca", M, {2024,3,2}),
    lend(S, ~"Persuasion", M, {2024,2,28}),
    {ok, _} = library:checkin(S, B, Closed),
    {ok, [First, Returned, Third, Later, Earlier]} = zev_store:all(S, library_loan),
    {ok, Books} = zev_store:all(S, library_book),

    ?assertEqual({ok, 2}, library:extend_due_date(S, Closed, Reopens)),
    {ok, [NewFirst, Returned, NewThird, Later, Earlier] = After} = zev_store:all(S, library_loan),
    [begin
        ?assertEqual(maps:remove('__meta__', Old#{due := Reopens}), maps:remove('__meta__', New)),
        ?assertEqual({error, conflict}, library:checkin(S, Old, Reopens))
    end || {Old, New} <- [{First, NewFirst}, {Third, NewThird}]],
    ?assertEqual({ok, 0}, library:extend_due_date(S, Closed, Reopens)),
    ?assertEqual({ok, After}, zev_store:all(S, library_loan)),
    ?assertEqual({ok, Books}, zev_store:all(S, library_book)),
    {ok, _} = library:checkin(S, A, Reopens),
    {ok, _} = library:checkin(S, C, Reopens).

loan_pages(S) ->
    {ok, #{id := Ada} = Member} = zev_store:create(S, library_member, #{name => ~"Ada"}),
    {ok, #{id := Kim}} = zev_store:create(S, library_member, #{name => ~"Kim"}),
    Today = {2024,2,1},
    Later = lend(S, ~"Dune", Ada, {2024,1,20}),
    Earlier = lend(S, ~"Emma", Ada, {2024,1,10}),
    lend(S, ~"It", Kim, {2024,1,10}),
    lend(S, ~"Rebecca", Ada, Today),
    {ok, All} = library:overdue(S, Today),
    ?assertMatch([_,_,_], All),
    ?assertEqual({ok, #{rows => All, next => done}}, library:loans(S, library:overdue(Today), 4)),
    Where = library:overdue_for(Ada, Today),
    {ok, #{rows := [First], next := Next}} = library:loans(S, Where, 1),
    ?assertMatch(#{id := Earlier, member := Member, book := #{title := ~"Emma"}}, First),
    {ok, #{rows := [Last], next := done}} = zev_store:page(S, Next),
    ?assertMatch(#{id := Later, member := Member, book := #{title := ~"Dune"}}, Last),
    {ok, _} = library:checkin(S, Later, Today),
    ?assertEqual({ok, #{rows => [], next => done}}, zev_store:page(S, Next)).

member_loans(S) ->
    [Never, Returned, Current, Mixed, Two] = [begin
        {ok, Member} = zev_store:create(S, library_member, #{name => Name}),
        Member
    end || Name <- [~"Ada", ~"Kim", ~"Leo", ~"Ada", ~"Sam"]],
    Today = {2024,2,1},
    Early = {2024,1,5},
    Later = {2024,1,20},
    [begin
        Loan = lend(S, ~"Dune", Id, Early),
        {ok, _} = library:checkin(S, Loan, Today)
    end || #{id := Id} <- [Returned, Mixed]],
    lend(S, ~"Emma", maps:get(id, Current), Today),
    lend(S, ~"It", maps:get(id, Mixed), Later),
    lend(S, ~"Emma", maps:get(id, Two), Later),
    lend(S, ~"Rebecca", maps:get(id, Two), Later),

    {ok, Loaded} = zev_store:all(S, library_member, #{include => [loans]}),
    Late = fun(#{due := Due, returned := Date}) -> Due < Today andalso Date =:= null end,
    Clear = [maps:remove(loans, M) || #{loans := Loans} = M <- Loaded, not lists:any(Late, Loans)],
    ?assertEqual([Never, Returned, Current], Clear),
    ?assertEqual({ok, Clear}, library:members_without_overdue(S, Today)),

    Find = fun(Where) -> zev_store:all(S, library_member, #{where => Where}) end,
    ?assertEqual({ok, [Never]}, Find([{loans, none, []}])),
    ?assertEqual({ok, [Returned, Current, Mixed, Two]}, Find([{loans, any, #{}}])),
    Overdue = [{loans, any, library:overdue(Today)}],
    ?assertEqual({ok, [Mixed, Two]}, Find(Overdue)),
    Query = #{where => Overdue, order_by => [{name, asc}], limit => 1},
    {ok, #{rows := [Mixed], next := Next}} = zev_store:page(S, library_member, Query),
    ?assertEqual({ok, #{rows => [Two], next => done}}, zev_store:page(S, Next)),
    Emma = {book, any, #{title => ~"Emma"}},
    ?assertEqual({ok, [Two]}, Find([{loans, any, [Emma | library:overdue(Today)]}])),
    Summary = #{where => Overdue, group_by => name, select => #{members => count}},
    ?assertEqual({ok, [#{name => ~"Ada", members => 1}, #{name => ~"Sam", members => 1}]},
                 zev_store:summarize(S, library_member, Summary)),
    [_, _, _, MixedLoans, TwoLoans] = Loaded,
    ?assertEqual({ok, [MixedLoans, TwoLoans]},
        zev_store:all(S, library_member, #{where => Overdue, include => [loans]})),

    %% Only Mixed has both an early loan and an open one. They are different books.
    ?assertEqual({ok, []}, Find([{loans, any, #{due => Early, returned => null}}])),
    ?assertEqual({ok, [Mixed]}, Find([{loans, any, #{due => Early}},
                                    {loans, any, #{returned => null}}])).

relationship_validation_test() ->
    %% Invalid filters must fail before touching these unmigrated tables.
    with_connection(fun(M) -> zev_store:open(":memory:", M) end, library:models(), fun(S) ->
        [?assertEqual({error, invalid_query},
                      zev_store:all(S, library_member, #{where => [Bad]}))
            || Bad <- [{missing, any, []}, {name, none, []}, {loans, any, true},
                       {loans, none, #{name => ~"Ada"}}, {loans, any, #{due => 1}},
                       {loans, any, [{book, none, #{available => 1}}]},
                       {loans, none, [{id, eq, 1} | bad]},
                       {related, any, id, loans, member_id, []}]],
        Where = [{loans, none, [{id, in, lists:seq(1, 32765)}]}],
        ?assertEqual({error, invalid_query},
                     zev_store:page(S, library_member, #{where => Where, limit => 1}))
    end).

summary_parameter_limit_test() ->
    with_store(fun(M) -> zev_store:open(":memory:", M) end, fun(S) ->
        Ids = lists:seq(1, 32766),
        Query = #{group_by => available, select => #{n => count}, where => [{id, in, Ids}]},
        ok = zev_store:transaction(S, fun(Tx) ->
            ?assertEqual({error, invalid_query},
                zev_store:summarize(Tx, library_book, Query#{limit => 1})),
            ?assertEqual({ok, []}, zev_store:summarize(Tx, library_book, Query)),
            ok
        end)
    end).

summary_validation_test() ->
    %% No migrations. A query that reaches the adapter would need tables.
    with_connection(fun(M) -> zev_store:open(":memory:", M) end, library:models(), fun(S) ->
        Q = #{group_by => member_id, select => #{books => count}},
        [?assertEqual({error, invalid_query}, zev_store:summarize(S, library_loan, Bad)) ||
            Bad <- [#{}, Q#{group_by := unknown}, Q#{select := #{}}, Q#{include => [member]},
                    Q#{where => #{books => 1}}, Q#{order_by => [{due, asc}]}, Q#{limit => 0},
                    Q#{select := #{member_id => count}}, Q#{select := #{'__meta__' => count}},
                    Q#{select := #{age => {max, missing}}}, Q#{select := #{bad => ~"sql"}},
                    Q#{select := #{title => {related, book, title}}},
                    Q#{select := #{bad => {related, member, unknown}}}]],
        [?assertEqual({error, invalid_query}, zev_store:summarize(S, library_book,
            #{group_by => id, select => #{value => Expr}}))
            || Expr <- [{related, loans, due}, {min, available}]]
    end).

%% PostgreSQL returns at most 1664 columns and SQLite 2000. A wider summary
%% is a mistake in the query, not an outage.
summary_width_test_() ->
    Select = fun(N) -> #{list_to_atom("n" ++ integer_to_list(I)) => count || I <- lists:seq(1, N)} end,
    [{atom_to_list(A) ++ " summary_width", {timeout, 20, fun() ->
        with_database(A, fun(Open) -> with_store(Open, fun(S) ->
            {ok, _} = zev_store:create(S, library_book, #{title => ~"Dune"}),
            Q = #{group_by => id, select => Select(1663)},
            {ok, [Widest]} = zev_store:summarize(S, library_book, Q),
            ?assertEqual(1664, map_size(Widest)),
            [?assertEqual({error, invalid_query},
                          zev_store:summarize(S, library_book, Q#{select := Select(N)}))
                || N <- [1664, 2500]],
            ?assertEqual({ok, []}, zev_store:all(S, library_loan))
        end) end)
    end}} || A <- [zev_memory | databases()]].

parent_groups_test_() ->
    [{atom_to_list(A) ++ " parent_groups", fun() ->
        with_database(A, fun(Open) -> with_connection(Open, [zev_shelf], fun parent_groups/1) end)
    end} || A <- [zev_memory | databases()]].

parent_groups(S) ->
    ok = zev_store:migrate(S),
    {ok, #{id := Id} = Arts} = zev_store:create(S, zev_shelf, #{name => ~"Arts"}),
    {ok, #{id := Music}} = zev_store:create(S, zev_shelf, #{parent_id => Id, name => ~"Music"}),
    {ok, _} = zev_store:create(S, zev_shelf, #{parent_id => Id, name => ~"Painting"}),
    Query = #{group_by => parent_id, where => [{name, ne, ~"Closed"}],
              select => #{name => {related, parent, name}, 'child count' => count},
              order_by => [{name, desc}]},
    ?assertEqual({ok, [#{parent_id => Id, name => ~"Arts", 'child count' => 2},
                       #{parent_id => null, name => null, 'child count' => 1}]},
                 zev_store:summarize(S, zev_shelf, Query)),
    {ok, Jazz} = zev_store:create(S, zev_shelf, #{parent_id => Music, name => ~"Jazz"}),
    Shelves = fun(Where) -> zev_store:all(S, zev_shelf, #{where => Where}) end,
    ?assertEqual({ok, [Arts]}, Shelves([{parent, none, []}])),
    ?assertEqual({ok, [Jazz]}, Shelves([{parent, any, [{parent, any, #{name => ~"Arts"}}]}])),
    Chain = lists:foldl(fun(_, W) -> [{parent, any, W}] end, #{name => ~"Arts"}, lists:seq(1, 16)),
    ?assertEqual({error, invalid_query}, Shelves([{parent, none, Chain}])),
    ?assertEqual({ok, []}, Shelves(Chain)),
    %% Separate nested relations must keep their own bindings and aliases.
    ?assertEqual({ok, [Jazz]}, Shelves([
        {parent, any, [{parent, any, #{name => ~"Arts"}}]},
        {parent, none, [{parent, any, #{name => ~"Music"}}]}])).

borrower_report(S) ->
    Today = {2024,2,1},
    Report = fun() ->
        {ok, Loans} = library:overdue(S, Today),
        {ok, Rows} = library:overdue_by_member(S, Today),
        ?assertEqual(summarize_loans(Loans), Rows),
        Rows
    end,
    ?assertEqual([], Report()),
    [Ada, Kim, OtherAda] = [begin
        {ok, #{id := Id}} = zev_store:create(S, library_member, #{name => Name}),
        Id
    end || Name <- [~"Ada", ~"Kim", ~"Ada"]],
    Early = {2024,1,5},
    Later = {2024,1,20},
    lend(S, ~"Dune", Ada, Later),
    Returned = lend(S, ~"Emma", Ada, {2024,1,10}),
    lend(S, ~"Rebecca", OtherAda, Early),
    lend(S, ~"It", Kim, Early),
    lend(S, ~"Persuasion", Kim, Today),
    A = #{member_id => Ada, name => ~"Ada", books => 2, oldest => {2024,1,10}},
    B = #{member_id => Kim, name => ~"Kim", books => 1, oldest => Early},
    C = #{member_id => OtherAda, name => ~"Ada", books => 1, oldest => Early},
    ?assertEqual([A,B,C], Report()),
    {ok, _} = library:checkin(S, Returned, Today),
    ?assertEqual([B,C,A#{books := 1, oldest := Later}], Report()).

%% Rank the loaded loans independently of the database query.
summarize_loans(Loans) ->
    Borrower = fun(#{member := #{id := Id, name := Name}}) -> {Id, Name} end,
    Dates = maps:groups_from_list(Borrower, fun(#{due := Due}) -> Due end, Loans),
    Ranks = [{-length(Days), lists:min(Days), Id, Name} || {Id, Name} := Days <- Dates],
    [#{member_id => Id, name => Name, books => -Count, oldest => Day}
        || {Count, Day, Id, Name} <- lists:sort(Ranks)].

book_counts(S) ->
    Early = {1965,8,1},
    Late = {1984,1,1},
    [begin
        {ok, _} = zev_store:create(S, library_book,
            #{title => ~"Edition", available => Available, published => Published})
    end || {Available, Published} <- [{false,null}, {true,Late}, {true,null}, {true,Early}]],
    Query = #{group_by => available, order_by => [{books, desc}],
              select => #{books => count, dated => {count, published},
                          first => {min, published}, last => {max, published}}},
    A = #{available => true, books => 3, dated => 2, first => Early, last => Late},
    B = #{available => false, books => 1, dated => 0, first => null, last => null},
    ?assertEqual({ok, [A,B]}, zev_store:summarize(S, library_book, Query)),
    ?assertEqual({ok, [A]}, zev_store:summarize(S, library_book, Query#{limit => 1})).

snapshot(S) ->
    #{today := Today, first := A, second := B} = library_fixtures:namesakes(S),
    {ok, Clear} = zev_store:create(S, library_member, #{name => ~"Kim"}),
    {ok, #{overdue := Loans, borrowers := Borrowers, clear := [Clear]}} =
        library:dashboard(S, Today),
    ?assertEqual([A,A,B], [Id || #{member := #{id := Id}} <:- Loans]),
    ?assertMatch([#{member_id := A, books := 2}, #{member_id := B, books := 1}], Borrowers),
    %% Use the same view for point reads, association loads and both pages.
    ok = zev_store:snapshot(S, fun(View) ->
        {ok, Member} = zev_store:get(View, library_member, A),
        ?assertMatch({ok, #{loans := [_, _]}}, zev_store:load(View, Member, [loans])),
        {ok, #{rows := First, next := Next}} = library:loans(View, library:overdue(Today), 2),
        {ok, #{rows := Last, next := done}} = zev_store:page(View, Next),
        ?assertEqual(Loans, First ++ Last)
    end).

read_only(S) ->
    {Book, _} = seed(S),
    Title = #{title => ~"Emma"},
    Change = zev_model:change(Book, Title),
    ok = zev_store:snapshot(S, fun(View) ->
        ?assertEqual({error, read_only}, zev_store:create(View, library_book, Title)),
        ?assertEqual({error, read_only}, zev_store:create(View, library_book, #{})),
        ?assertEqual({error, read_only}, zev_store:update(View, Book, Title)),
        ?assertEqual({error, read_only}, zev_store:save(View, Change)),
        ?assertEqual({error, read_only}, zev_store:save_all(View, [Change])),
        ?assertEqual({error, read_only}, zev_store:save_all(View, [])),
        ?assertEqual({error, read_only}, zev_store:delete(View, Book)),
        ?assertEqual({error, invalid_transaction}, zev_sql:select(View, ~"SELECT 1", [])),
        Never = fun(_) -> error(nested) end,
        ?assertEqual({error, in_transaction}, zev_store:transaction(View, Never)),
        ?assertEqual({error, in_transaction}, zev_store:snapshot(View, Never)),
        ?assertEqual({error, in_transaction}, zev_store:migrate(View)),
        ?assertEqual({ok, [Book]}, zev_store:all(View, library_book))
    end),
    ?assertMatch({ok, #{title := ~"Emma"}}, zev_store:save(S, Change)).

snapshot_lifetime(S) ->
    {Book, _} = seed(S),
    Read = fun(View) -> zev_store:all(View, library_book) end,
    Expired = zev_store:snapshot(S, fun(View) ->
        ?assertEqual({error, busy}, Read(S)),
        Parent = self(),
        spawn(fun() -> Parent ! {read, Read(View)} end),
        receive {read, R} -> ?assertEqual({error, invalid_transaction}, R)
        after 1000 -> error(timeout)
        end,
        View
    end),
    ?assertEqual({error, invalid_transaction}, Read(Expired)),
    ?assertThrow(stop, zev_store:snapshot(S, fun(V) -> Read(V), throw(stop) end)),
    ?assertEqual(not_found, zev_store:snapshot(S, fun(V) -> zev_store:get(V, library_book, 999) end)),
    ?assertEqual({ok, [Book]}, zev_store:snapshot(S, Read)).

snapshot_owner_exit(S) ->
    {Book, _} = seed(S),
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() ->
        zev_store:snapshot(S, fun(View) ->
            {ok, [Book]} = zev_store:all(View, library_book),
            Parent ! {reading, self()},
            receive stop -> ok end
        end)
    end),
    receive {reading, Pid} -> exit(Pid, kill) after 1000 -> error(timeout) end,
    receive {'DOWN', Ref, process, Pid, killed} -> ok after 1000 -> error(timeout) end,
    ?assertEqual({ok, [Book]}, after_exit(S, 500)),
    ?assertEqual(ok, zev_store:delete(S, Book)).

unsupported_snapshot_test() ->
    %% An adapter implementing ordinary transactions alone cannot promise this view.
    Options = {zev_memory, ":memory:", before_commit},
    {ok, S} = zev_store:open(zev_lost_reply, Options, library:models()),
    try
        ok = zev_store:migrate(S),
        ?assertEqual({error, unsupported}, zev_store:snapshot(S, fun(_) -> error(ran) end)),
        ?assertEqual({ok, []}, zev_store:all(S, library_book))
    after ok = zev_store:close(S) end.

transactions(S) ->
    ?assertError(oops, zev_store:transaction(S, fun(Tx) -> seed(Tx), error(oops) end)),
    ?assertEqual({ok, []}, zev_store:all(S, library_book)),
    {ok, Expired} = zev_store:transaction(S, fun(Tx) ->
        seed(Tx),
        ?assertEqual({error, busy}, zev_store:all(S, library_book)),
        ?assertEqual({error, in_transaction}, zev_store:transaction(Tx, fun(_) -> ok end)),
        Parent = self(),
        spawn(fun() -> Parent ! {read, zev_store:all(Tx, library_book)} end),
        receive {read, R} -> ?assertEqual({error, invalid_transaction}, R) after 1000 -> error(timeout) end,
        {ok, Tx}
    end),
    ?assertEqual({error, invalid_transaction}, zev_store:all(Expired, library_book)),
    ?assertMatch({ok, [#{title := ~"Dune"}]}, zev_store:all(S, library_book)).

%% A constraint error the application handles should only undo that statement.
handled_constraint(S) ->
    Input = #{title => ~"Dune", catalog_number => ~"A"},
    ok = zev_store:transaction(S, fun(Tx) ->
        {ok, _} = zev_store:create(Tx, library_book, Input),
        ?assertEqual({error, unique}, zev_store:create(Tx, library_book, Input)),
        {ok, _} = zev_store:create(Tx, library_book, Input#{catalog_number := ~"B"}),
        ok
    end),
    ?assertMatch({ok, [#{catalog_number := ~"A"}, #{catalog_number := ~"B"}]},
        zev_store:all(S, library_book)).

owner_exit(S) ->
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() ->
        zev_store:transaction(S, fun(Tx) ->
            seed(Tx),
            Parent ! {written, self()},
            receive stop -> ok end
        end)
    end),
    receive {written, Pid} -> exit(Pid, kill) after 1000 -> error(timeout) end,
    receive {'DOWN', Ref, process, Pid, killed} -> ok after 1000 -> error(timeout) end,
    ?assertEqual({ok, []}, after_exit(S, 500)),
    {Book, _} = seed(S),
    ?assertEqual({ok, [Book]}, zev_store:all(S, library_book)).

after_exit(S, Attempts) ->
    case zev_store:all(S, library_book) of
        {error, busy} when Attempts > 0 -> timer:sleep(2), after_exit(S, Attempts-1);
        Result -> Result
    end.

batch(S) ->
    New = zev_model:change(library_member, #{name => ~"N"}),
    {ok, Members} = zev_store:save_all(S, lists:duplicate(501, New)),
    %% A repeated original conflicts in the second group. Handling the
    %% failure must leave even the first group's revisions unchanged.
    Edits = [zev_model:change(M, #{name => ~"Ada"}) || M <- Members],
    ok = zev_store:transaction(S, fun(Tx) ->
        ?assertEqual({error, {change, 502, conflict}}, zev_store:save_all(Tx, Edits ++ [hd(Edits)])),
        ok
    end),
    ?assertEqual({ok, Members}, zev_store:all(S, library_member)),
    %% Two intentional lookups, first for 500 members and then for one.
    {{ok, Rows}, #{queries := 3, repeated := [#{model := library_loan, calls := 2,
                                               where := [{member_id, in}]}]}} =
        zev_inspect:trace(S, fun(Db) ->
            zev_store:all(Db, library_member, #{include => [loans]})
        end),
    ?assertEqual(501, length([ok || #{loans := []} <- Rows])).

new_path() ->
    filename:join(os:getenv("TMPDIR", "/tmp"),
        "library-" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(12))) ++ ".db").

%% The first version of the application only maintained a catalogue.
schema() ->
    #{table => books,
      fields => #{title => #{type => text, required => true},
                  catalog_number => #{type => text, unique => true}}}.

evolve_library(Open) ->
    {ok, #{id := Id, '__meta__' := #{revision := Rev}}} =
        with_connection(Open, [?MODULE], fun(First) ->
            ok = zev_store:migrate(First),
            zev_store:create(First, ?MODULE, #{title => ~"Dune", catalog_number => ~"A1"})
        end),
    with_connection(Open, library:models(), fun(New) ->
        ?assertEqual({ok, [{add, books, available}, {add, books, published},
            {create, loans}, {create, members}, {create, receipts}, {create, zev_backfills}]
            ++ loan_indexes()}, zev_store:plan(New)),
        ok = zev_store:migrate(New),
        ?assertEqual({ok, []}, zev_store:plan(New)),
        {ok, #{available := true, published := null, title := ~"Dune",
               catalog_number := ~"A1", '__meta__' := #{revision := Rev}}} =
            zev_store:get(New, library_book, Id),
        {ok, #{id := M}} = zev_store:create(New, library_member, #{name => ~"Ada"}),
        ?assertMatch({ok, #{book_id := Id}}, library:checkout(New, Id, M, {2026,12,31}))
    end),
    with_connection(Open, [?MODULE], fun(Older) ->
        ?assertMatch({error, {removed_table, _}}, zev_store:all(Older, ?MODULE)),
        ?assertMatch({error, {removed_table, _}}, zev_store:migrate(Older))
    end).

index_upgrade(Open) ->
    #{library_loan := #{indexes := [Due, Member]} = Loan} = All = zev_model:schemas(library:models()),
    With = fun(Indexes) -> All#{library_loan := Loan#{indexes := Indexes}} end,
    {Day, Rows} = with_connection(Open, With([]), fun(S) ->
        ok = zev_store:migrate(S),
        #{today := Today} = library_fixtures:namesakes(S),
        {Today, zev_store:all(S, library_loan)}
    end),
    with_connection(Open, With([Member]), fun(S) ->
        Plan = [{index, loans, Member}],
        ?assertEqual({ok, #{}}, zev_inspect:drift(S)),
        ?assertEqual({ok, Plan}, zev_store:plan(S)),
        ?assertEqual({error, {migration_required, Plan}}, zev_store:all(S, library_loan)),
        ok = zev_store:migrate(S)
    end),
    with_connection(Open, library:models(), fun(S) ->
        ?assertEqual({ok, [{index, loans, Due}]}, zev_store:plan(S)),
        ok = zev_store:migrate(S),
        ok = zev_store:migrate(S)
    end),
    with_connection(Open, With([Member, Due]), fun(S) ->
        ?assertEqual({ok, []}, zev_store:plan(S)),
        ?assertEqual(Rows, zev_store:all(S, library_loan)),
        {ok, [First, Second, Third]} = library:overdue(S, Day),
        {ok, _} = library:checkin(S, First, Day),
        ?assertEqual({ok, [Second, Third]}, library:overdue(S, Day))
    end),
    [with_connection(Open, With(Indexes), fun(S) ->
        ?assertEqual({error, {incompatible_schema, loans}}, zev_store:plan(S)),
        ?assertEqual({error, {incompatible_schema, loans}}, zev_store:migrate(S))
    end) || Indexes <- [[Due], [Due#{on := [id, due]}, Member], [maps:remove(where, Due), Member]]].

catalog_number(#{id := Id}) -> <<"LIB-", (integer_to_binary(Id))/binary>>.

catalog_numbers(S) ->
    {ok, First} = zev_store:create(S, library_book, #{title => ~"Emma"}),
    {ok, Kept} = zev_store:create(S, library_book, #{title => ~"Dune", catalog_number => ~"A1"}),
    {ok, Last} = zev_store:create(S, library_book, #{title => ~"Emma"}),
    {ok, #{changes := Edits} = Plan} = library:catalog_numbers(S),
    ?assertEqual([zev_model:change(B, #{catalog_number => catalog_number(B)})
                  || B <- [First, Last]], Edits),
    ?assertEqual({ok, [First, Kept, Last]}, zev_store:all(S, library_book)),
    ?assertEqual({ok, []}, zev_store:all(S, zev_backfill)),
    {ok, Entry} = zev_backfill:apply(S, Plan),
    ?assertMatch(#{name := ~"catalog_numbers", model := ~"library_book", rows := 2}, Entry),
    ?assert(zev_model:valid(timestamp, maps:get(applied_at, Entry))),
    ?assertEqual({error, already_applied}, zev_backfill:apply(S, Plan)),
    ?assertEqual({error, already_applied}, library:catalog_numbers(S)),
    ?assertEqual({ok, [Entry]}, zev_store:all(S, zev_backfill)),
    {ok, [A, Kept, B]} = zev_store:all(S, library_book),
    [begin
        Expected = Old#{catalog_number := catalog_number(Old)},
        ?assertEqual(maps:remove('__meta__', Expected), maps:remove('__meta__', New)),
        ?assertEqual({error, conflict}, zev_store:update(S, Old, #{title => ~"Stale"}))
    end || {Old, New} <- [{First, A}, {Last, B}]].

stale_backfill(S) ->
    {Book, _} = seed(S),
    {ok, #{changes := [Edit]} = Plan} = library:catalog_numbers(S),
    Altered = Edit#{submitted := #{catalog_number => ~"Other"}},
    ?assertEqual({error, stale_plan}, zev_backfill:apply(S, Plan#{changes := [Altered]})),
    {ok, Added} = zev_store:create(S, library_book, #{title => ~"Emma"}),
    ?assertEqual({error, stale_plan}, zev_backfill:apply(S, Plan)),
    {ok, Both} = library:catalog_numbers(S),
    ok = zev_store:delete(S, Added),
    ?assertEqual({error, stale_plan}, zev_backfill:apply(S, Both)),
    {ok, Revised} = zev_store:update(S, Book, #{title => ~"Dune Messiah"}),
    ?assertEqual({error, stale_plan}, zev_backfill:apply(S, Plan)),
    ?assertEqual({ok, [Revised]}, zev_store:all(S, library_book)),
    ?assertEqual({ok, []}, zev_store:all(S, zev_backfill)).

backfill_collision(S) ->
    {First, _} = seed(S),
    {ok, Second} = zev_store:create(S, library_book, #{title => ~"Emma"}),
    {ok, Taken} = zev_store:create(S, library_book,
        #{title => ~"It", catalog_number => catalog_number(Second)}),
    {ok, Plan} = library:catalog_numbers(S),
    ?assertEqual({error, {change, 2, unique}}, zev_backfill:apply(S, Plan)),
    ?assertEqual({ok, [First, Second, Taken]}, zev_store:all(S, library_book)),
    ?assertEqual({ok, []}, zev_store:all(S, zev_backfill)).

backfill_validation(S) ->
    {Book, _} = seed(S),
    {ok, Bad} = zev_backfill:plan(S, ~"titles", library_book, #{},
        fun(_) -> #{title => ~" "} end),
    ?assertMatch(#{changes := [#{errors := #{title := blank}}]}, Bad),
    ?assertEqual({error, {change, 1, {validation, #{title => blank}}}},
                 zev_backfill:apply(S, Bad)),
    ?assertEqual({ok, []}, zev_store:all(S, zev_backfill)),
    {ok, Empty} = zev_backfill:plan(S, ~"titles", library_book, #{title => ~"Emma"},
        fun(_) -> #{title => ~"Emma by Jane Austen"} end),
    ?assertMatch({ok, #{rows := 0}}, zev_backfill:apply(S, Empty)),
    ?assertEqual({error, already_applied}, zev_backfill:apply(S, Empty)),
    ?assertEqual({ok, [Book]}, zev_store:all(S, library_book)).

backfill_race(Open) ->
    {Entry, Book} = with_store(Open, fun(S) ->
        {Original, _} = seed(S),
        {ok, Plan} = library:catalog_numbers(S),
        with_connection(Open, library:models(), fun(Other) ->
            {ok, []} = zev_store:plan(Other),
            Parent = self(),
            Workers = [spawn(fun() ->
                receive go -> Parent ! {self(), zev_backfill:apply(Store, Plan)} end
            end) || Store <- [S, Other]],
            [P ! go || P <- Workers],
            Results = [receive {P, Result} -> Result after 2000 -> error(timeout) end || P <- Workers],
            [{error, already_applied}, {ok, Winner}] = lists:sort(Results),
            {ok, [Saved]} = zev_store:all(S, library_book),
            ?assertEqual(catalog_number(Original), maps:get(catalog_number, Saved)),
            {Winner, Saved}
        end)
    end),
    with_connection(Open, library:models(), fun(Reopened) ->
        ?assertEqual({ok, [Book]}, zev_store:all(Reopened, library_book)),
        ?assertEqual({ok, [Entry]}, zev_store:all(Reopened, zev_backfill)),
        ?assertEqual({error, already_applied}, library:catalog_numbers(Reopened))
    end).

backfill_recovery(Open) ->
    {Original, Plan} = with_store(Open, fun(S) ->
        {Book, _} = seed(S),
        {ok, Preview} = library:catalog_numbers(S),
        {Book, Preview}
    end),
    Interrupt = fun(When) ->
        {ok, S} = Open({lose_reply, When}),
        ?assertEqual({error, unavailable}, zev_backfill:apply(S, Plan)),
        ?assertEqual({error, unavailable}, zev_store:all(S, zev_backfill))
    end,

    Interrupt(before_commit),
    with_connection(Open, library:models(), fun(S) ->
        ?assertEqual({ok, []}, zev_store:all(S, zev_backfill)),
        ?assertEqual({ok, [Original]}, zev_store:all(S, library_book)),
        ?assertEqual({ok, Plan}, library:catalog_numbers(S))
    end),

    Interrupt(after_commit),
    with_connection(Open, library:models(), fun(S) ->
        ?assertMatch({ok, [#{name := ~"catalog_numbers", rows := 1}]},
                     zev_store:all(S, zev_backfill)),
        {ok, [Updated]} = zev_store:all(S, library_book),
        ?assertEqual(catalog_number(Original), maps:get(catalog_number, Updated)),
        ?assertEqual({error, already_applied}, zev_backfill:apply(S, Plan))
    end).

%% Reproduce the previous table layout. A historical loan has no issue time.
legacy_loan(Open) ->
    Schemas = zev_model:schemas(library:models()),
    Old = maps:update_with(library_loan, fun(#{fields := Fields} = Spec) ->
        Spec#{fields := maps:remove(issued_at, Fields), indexes := []}
    end, maps:without([zev_backfill, library_receipt], Schemas)),
    {ok, #{id := Id} = Loan} = with_connection(Open, Old, fun(S) ->
        ok = zev_store:migrate(S),
        {Book, #{id := M}} = seed(S),
        {ok, #{id := B}} = zev_store:update(S, Book, #{available => false}),
        zev_store:create(S, library_loan, #{book_id => B, member_id => M, due => {2024,3,1}})
    end),
    with_connection(Open, library:models(), fun(S) ->
        ?assertEqual({ok, [{add, loans, issued_at}, {create, receipts}, {create, zev_backfills}]
            ++ loan_indexes()}, zev_store:plan(S)),
        ok = zev_store:migrate(S),
        ?assertEqual({ok, []}, zev_store:all(S, library_receipt)),
        ?assertEqual({ok, Loan#{issued_at => null}}, zev_store:get(S, library_loan, Id)),
        ?assertEqual({error, {validation, #{issued_at => immutable}}},
            zev_store:update(S, Loan, #{issued_at => {{2024,2,16},{12,0,0}}})),
        ?assertMatch({ok, #{available := true}}, library:checkin(S, Loan, {2024,3,4})),
        ?assertMatch({ok, #{issued_at := null}}, zev_store:get(S, library_loan, Id))
    end).

stale_return(Open) ->
    with_store(Open, fun(S) ->
        {#{id := B}, #{id := M}} = seed(S),
        At = {{2024,3,1},{12,30,0}},
        {ok, #{id := L} = Loan} = library:checkout(S, B, M, {2024,3,15}, At),
        Draft = zev_model:change(Loan, #{returned => {2024,3,3}}),
        ?assertEqual(#{}, maps:get(errors, Draft)),
        with_connection(Open, library:models(), fun(Other) ->
            {ok, _} = library:checkin(Other, L, {2024,3,2})
        end),
        ?assertEqual({error, conflict}, library:checkin(S, Loan, {2024,3,3})),
        ?assertEqual({error, conflict}, zev_store:save(S, Draft)),
        ?assertMatch({ok, #{issued_at := At, returned := {2024,3,2}}},
            zev_store:get(S, library_loan, L))
    end).

stale_book_form(Open) ->
    with_store(Open, fun(S) ->
        {#{id := Id} = Book, _} = seed(S),
        {ok, #{'__meta__' := #{revision := Rev} = Meta} = Newer} =
            with_connection(Open, library:models(), fun(Other) ->
                zev_store:update(Other, Book, #{title => ~"Dune Messiah"})
            end),
        %% Even submitting the current revision cannot refresh a stale original.
        Form = library:book_form(Book, #{~"title" => ~"Children of Dune", ~"revision" => Rev,
                                         ~"__meta__" => Meta}),
        ?assertEqual(Book, maps:get(original, Form)),
        ?assertEqual({error, conflict}, zev_store:save(S, Form)),
        ?assertEqual({ok, Newer}, zev_store:get(S, library_book, Id))
    end).

unsupported_report_test() ->
    with_database(zev_memory, fun(Open) ->
        with_store(Open, fun(S) ->
            ?assertEqual({error, unsupported},
                zev_store:transaction(S, fun(Tx) -> library:readers_in_common(Tx, 1) end))
        end)
    end).

native_report(Open) ->
    with_store(Open, fun(S) ->
        Read = fun(Tx) -> zev_sql:select(Tx, ~"SELECT title FROM books", []) end,
        ?assertEqual({error, invalid_transaction}, Read(S)),
        {ok, Expired} = zev_store:transaction(S, fun(Tx) ->
            Parent = self(),
            spawn(fun() -> Parent ! {report, Read(Tx)} end),
            receive {report, R} -> ?assertEqual({error, invalid_transaction}, R)
            after 1000 -> error(timeout) end,
            Title = ~"Ada's $1; 雪",
            {ok, #{id := Id}} = zev_store:create(Tx, library_book, #{title => Title}),
            %% Reordered and repeated slots must be bound by number.
            SQL = ~"""
                SELECT title, published FROM books
                WHERE title = $2 AND id = $1 AND title = $2
                """,
            ?assertEqual({ok, [{Title, null}]}, zev_sql:select(Tx, SQL, [Id, Title])),
            ?assertEqual({ok, []}, zev_sql:select(Tx, SQL, [Id, ~"' OR 1=1 --"])),
            [?assertEqual({error, invalid_parameters}, zev_sql:select(Tx, SQL, Bad))
                || Bad <- [[Id], [Id, Title, 3], [1 bsl 63, Title], [Id, #{}], [Id | bad]]],
            ?assertEqual({error, invalid_parameters},
                         zev_sql:select(Tx, ~"SELECT title FROM books LIMIT $1", [~"three"])),
            ?assertEqual({error, invalid_query}, zev_sql:select(Tx, <<0>>, [])),
            [?assertMatch({error, {sql, _, _}}, zev_sql:select(Tx, Query, []))
                || Query <- [~"SELECT unknown FROM books", ~"DELETE FROM books", ~"COMMIT",
                             ~"SELECT title FROM books; SELECT id FROM loans"]],
            ?assertEqual({ok, [{Title}]}, Read(Tx)),
            {ok, _} = zev_store:create(Tx, library_book, #{title => ~"Emma"}),
            {ok, Tx}
        end),
        ?assertEqual({error, invalid_transaction}, Read(Expired)),
        ?assertMatch({ok, [_, _]}, zev_store:all(S, library_book))
    end).

readers_in_common(Open) ->
    with_store(Open, fun(S) ->
        Report = fun(Tx) -> library:readers_in_common(Tx, 1) end,
        ?assertEqual({ok, []}, zev_store:transaction(S, Report)),
        %% Two copies of Dune and two readers named Ada. The first reader
        %% borrowed the same copy twice and returned every book.
        {#{id := A}, #{id := Ada}} = seed(S),
        {#{id := B}, #{id := OtherAda}} = seed(S),
        {ok, #{id := C}} = zev_store:create(S, library_book, #{title => ~"Emma"}),
        Day = {2024,1,1},
        At = {Day, {9,0,0}},
        [begin
            {ok, Loan} = library:checkout(S, Id, Ada, Day, At),
            {ok, _} = library:checkin(S, Loan, Day)
        end || Id <- [A, B, C, B]],
        {ok, _} = library:checkout(S, B, OtherAda, Day, At),
        {ok, Emma} = zev_store:get(S, library_book, C),
        {ok, Before} = zev_store:transaction(S, Report),
        ?assertEqual([#{books => Pair, readers => 1} || Pair <- [{A,B}, {A,C}, {B,C}]], Before),

        %% Preview the second reader borrowing Emma, then cancel the checkout.
        {error, cancel} = zev_store:transaction(S, fun(Tx) ->
            {ok, _} = zev_store:update(Tx, Emma, #{available => false}),
            {ok, _} = zev_store:create(Tx, library_loan,
                #{book_id => C, member_id => OtherAda, issued_at => At, due => Day}),
            {ok, Loans} = zev_store:all(Tx, library_loan),
            ?assertEqual({ok, common_readers(Loans)}, Report(Tx)),
            ?assertEqual({ok, [#{books => {B,C}, readers => 2}]}, library:readers_in_common(Tx, 2)),
            ?assertEqual({ok, []}, library:readers_in_common(Tx, 3)),
            [?assertEqual({error, invalid_minimum}, library:readers_in_common(Tx, Bad))
                || Bad <- [0, -1, ~"2", 1 bsl 63]],
            {error, cancel}
        end),
        ?assertEqual({ok, Before}, zev_store:transaction(S, Report))
    end).

%% Compare each book's set of readers independently of the SQL report.
common_readers(Loans) ->
    Groups = maps:groups_from_list(fun(#{book_id := B}) -> B end,
                                   fun(#{member_id := M}) -> M end, Loans),
    Books = maps:map(fun(_, Ids) -> ordsets:from_list(Ids) end, Groups),
    Ranks = [{-length(ordsets:intersection(X, Y)), {A,B}}
             || A := X <- Books, B := Y <- Books, A < B],
    [#{books => Pair, readers => -N} || {N, Pair} <- lists:sort(Ranks), N < 0].

%% A competing return invalidates the middle edit. Keep both neighbors intact
%% even if the application handles the conflict and commits its transaction.
stale_batch(Open) ->
    with_store(Open, fun(S) ->
        {ok, #{id := M}} = zev_store:create(S, library_member, #{name => ~"Ada"}),
        [_, B, _] = [lend(S, T, M, {2024,2,29}) || T <- [~"Emma", ~"Dune", ~"It"]],
        {ok, [First, _, Last] = Loans} = zev_store:all(S, library_loan),
        Edits = [zev_model:change(L, #{due => {2024,3,1}}) || L <- Loans],
        with_connection(Open, library:models(), fun(Other) ->
            {ok, _} = library:checkin(Other, B, {2024,2,28})
        end),
        {ok, Returned} = zev_store:get(S, library_loan, B),
        ok = zev_store:transaction(S, fun(Tx) ->
            ?assertEqual({error, {change, 2, conflict}}, zev_store:save_all(Tx, Edits)),
            ok
        end),
        ?assertEqual({ok, [First, Returned, Last]}, zev_store:all(S, library_loan))
    end).

scoped_writers(Open) ->
    Rules = #{library_loan => {through, member}, library_member => #{name => ~"Ada"}},
    with_store(Open, fun(Db) ->
        {#{id := B}, #{id := A} = Member} = seed(Db),
        S = zev_store:scope(Db, Rules),
        {ok, #{id := Id} = Loan} = zev_store:create(S, library_loan, #{
            book_id => B, member_id => A, due => {2026,1,2}, issued_at => {{2026,1,1},{9,0,0}}}),
        Bind = fun(Row, Date) -> zev_model_form:bind(Row, [due], #{~"due" => Date}) end,
        with_connection(Open, library:models(), fun(Other) ->
            {ok, []} = zev_store:plan(Other),
            Peer = zev_store:scope(Other, Rules),
            {ok, Draft} = zev_store:get(Peer, library_loan, Id),
            {ok, Current} = zev_store:transaction(S, fun(Tx) ->
                {ok, Loan} = zev_store:get(Tx, library_loan, Id),
                ?assertEqual({error, busy}, zev_store:update(Other, Draft, #{due => {2026,1,3}})),
                {ok, Updated} = zev_store:save(Tx, Bind(Loan, ~"2026-01-04")),
                %% Ownership cannot change before this child edit commits.
                ?assertEqual({error, busy}, zev_store:update(Other, Member, #{name => ~"Kim"})),
                {ok, Updated}
            end),
            ?assertEqual({error, conflict}, zev_store:save(Peer, Bind(Draft, ~"2026-01-05"))),
            ?assertEqual({error, conflict}, zev_store:load(Peer, Draft, [member])),
            ?assertEqual({ok, Current}, zev_store:get(Peer, library_loan, Id)),
            %% A parent can change without advancing the child's revision.
            {ok, _} = zev_store:update(Other, Member, #{name => ~"Kim"}),
            ?assertEqual(not_found, zev_store:get(S, library_loan, Id)),
            ?assertEqual({error, conflict}, zev_store:update(S, Current, #{})),
            ?assertEqual({error, conflict}, zev_store:delete(S, Current)),
            ?assertEqual({ok, Current}, zev_store:get(Db, library_loan, Id))
        end)
    end).

%% Hold the second return open. SQLite reserves the writer up front.
%% PostgreSQL can extend the first loan before blocking on the second.
return_during_closure(Open) ->
    Closed = {2024,2,29},
    Reopens = {2024,3,1},
    with_store(Open, fun(S) ->
        {ok, #{id := M}} = zev_store:create(S, library_member, #{name => ~"Ada"}),
        A = lend(S, ~"Emma", M, Closed),
        B = lend(S, ~"Dune", M, Closed),
        {ok, First} = zev_store:get(S, library_loan, A),
        with_connection(Open, library:models(), fun(Other) ->
            {ok, []} = zev_store:plan(Other),
            {ok, Returned} = zev_store:transaction(S, fun(Tx) ->
                {ok, #{book_id := Id} = Loan} = zev_store:get(Tx, library_loan, B),
                {ok, Saved} = zev_store:update(Tx, Loan, #{returned => Closed}),
                {ok, Book} = zev_store:get(Tx, library_book, Id),
                {ok, _} = zev_store:update(Tx, Book, #{available => true}),
                ?assertEqual({error, busy}, library:extend_due_date(Other, Closed, Reopens)),
                {ok, Saved}
            end),
            ?assertEqual({ok, [First, Returned]}, zev_store:all(Other, library_loan)),
            ?assertEqual({ok, 1}, library:extend_due_date(Other, Closed, Reopens)),
            ?assertMatch({ok, [#{id := A, due := Reopens}, Returned]}, zev_store:all(S, library_loan))
        end)
    end).

%% A return can remove both the last visible loan and the next unseen one.
returns_between_pages(Open) ->
    Today = {2024,2,1},
    Next = with_store(Open, fun(S) ->
        {ok, #{id := M}} = zev_store:create(S, library_member, #{name => ~"Ada"}),
        [A,B,C,_] = [lend(S, T, M, {2024,1,15}) || T <- [~"Dune", ~"Emma", ~"It", ~"Rebecca"]],
        lend(S, ~"Persuasion", M, {2024,1,20}),
        {ok, #{rows := [#{id := A}, #{id := B}], next := Cursor}} =
            library:loans(S, library:overdue(Today), 2),
        with_connection(Open, library:models(), fun(Other) ->
            {ok, _} = library:checkin(Other, B, Today),
            {ok, _} = library:checkin(Other, C, Today)
        end),
        Cursor
    end),
    with_connection(Open, library:models(), fun(Reopened) ->
        {ok, #{rows := Rows, next := done}} = zev_store:page(Reopened, Next),
        ?assertMatch([#{book := #{title := ~"Rebecca"}}, #{book := #{title := ~"Persuasion"}}], Rows)
    end).

race_and_restart(Open) ->
    Models = library:models(),
    {Winner, Loan} = with_connection(Open, Models, fun(S1) ->
        ok = zev_store:migrate(S1),
        {#{id := B}, #{id := Ada}} = seed(S1),
        {ok, #{id := Kim}} = zev_store:create(S1, library_member, #{name => ~"Kim"}),
        with_connection(Open, Models, fun(S2) ->
            {ok, []} = zev_store:plan(S2),
            Parent = self(),
            Workers = [spawn(fun() ->
                receive go -> Parent ! {self(), M, library:checkout(S, B, M, {2026,12,31})} end
            end) || {S, M} <- [{S1, Ada}, {S2, Kim}]],
            [P ! go || P <- Workers],
            Results = [receive {P, M, R} -> {M, R} after 2000 -> error(timeout) end || P <- Workers],
            ?assertEqual(1, length([ok || {_, {error, already_borrowed}} <- Results])),
            [Success] = [{M, L} || {M, {ok, L}} <- Results],
            Success
        end)
    end),
    with_connection(Open, Models, fun(Restarted) ->
        ?assertEqual({ok, [Loan]}, zev_store:all(Restarted, library_loan)),
        ?assertMatch({ok, [#{book := #{available := false}, member := #{id := Winner}}]},
            library:overdue(Restarted, {2027,1,1}))
    end).

failed_open_test() ->
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() ->
        Result = zev_store:open([0], library:models()),
        Parent ! {self(), Result}
    end),
    receive
        {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(normal, Reason)
    after 1000 -> error(timeout)
    end,
    receive {Pid, Result} -> ?assertEqual({error, invalid_filename}, Result)
    after 1000 -> error(timeout)
    end.

reload_test() ->
    with_store(fun(Models) -> zev_store:open(":memory:", Models) end, fun(S) ->
        true = code:delete(library_book),
        try
            ?assertEqual({error, {validation, #{title => blank}}},
                zev_store:create(S, library_book, #{title => ~"  "}))
        after
            {module, library_book} = code:ensure_loaded(library_book),
            code:soft_purge(library_book)
        end
    end).
