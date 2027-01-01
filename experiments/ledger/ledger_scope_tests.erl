-module(ledger_scope_tests).
-include_lib("eunit/include/eunit.hrl").

%% Two independent stores see the same disposable database.
check(Adapter, Options) ->
    {ok, _} = application:ensure_all_started(Adapter),
    Open = fun() -> zev_store:open(Adapter, Options, ledger_owner:models()) end,
    {ok, Db} = Open(),
    try
        ok = zev_store:migrate(Db),
        {ok, Other} = Open(),
        try transfers(Db, Other) after zev_store:close(Other) end
    after zev_store:close(Db) end.

scope_test_() ->
    case init:get_argument(ledger_postgres) of
        error -> {timeout, 20, fun sqlite/0};
        {ok, [[]]} -> {timeout, 20, fun postgres/0}
    end.

sqlite() ->
    Name = binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(12))),
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "ledger-" ++ Name),
    ok = file:make_dir(Dir),
    try check(zev_sqlite, filename:join(Dir, "ledger.db"))
    after ok = file:del_dir_r(Dir) end.

postgres() ->
    Port = os:getenv("LEDGER_TEST_PG_PORT"),
    {ok, _} = application:ensure_all_started(zev_postgres),
    Conn = #{host => "127.0.0.1", port => list_to_integer(Port),
        username => "postgres", password => os:getenv("LEDGER_TEST_PG_PASSWORD"),
        database => "zev_adapter", ssl => required,
        ssl_opts => [{verify, verify_peer}, {server_name_indication, "localhost"},
                     {cacertfile, os:getenv("LEDGER_TEST_PG_CA")}]},
    {ok, C} = epgsql:connect(Conn),
    Schema = <<"ledger_", (binary:encode_hex(crypto:strong_rand_bytes(8), lowercase))/binary>>,
    try
        {ok, [], []} = epgsql:squery(C, [~"CREATE SCHEMA ", Schema]),
        try check(zev_postgres, #{connection => Conn, schema => Schema})
        after {ok, [], []} = epgsql:squery(C, [~"DROP SCHEMA ", Schema, ~" CASCADE"]) end
    after epgsql:close(C) end.

account(Db) ->
    {ok, #{id := Id}} = zev_store:create(Db, ledger_owner, #{main_cents => 0}),
    {ok, _} = zev_store:create(Db, ledger_bank, #{owner_id => Id, cents => 1000}),
    {ok, #{id := Cat}} = zev_store:create(Db, ledger_category, #{owner_id => Id, cents => 0}),
    {Id, Cat}.

params(Id) ->
    #{~"direction" => ~"to_category", ~"category_id" => integer_to_binary(Id), ~"amount" => ~"7.00"}.

transfers(Db, Other) ->
    {A, Food} = account(Db),
    {B, Rent} = account(Db),
    Alice = {A, 1},
    Bob = {B, 1},
    {ok, #{id := Travel}} = zev_store:create(Db, ledger_category, #{owner_id => A, cents => 0}),
    Input = (params(Food))#{~"owner_id" => integer_to_binary(B)},
    %% A link alone is not authority. Even an inconsistent imported entry
    %% pointing at Alice's category must stay out of her relationship.
    {ok, _} = zev_store:create(Db, ledger_entry, #{owner_id => B, category_id => Food,
        cents => 25, reason => ~"import"}),
    ?assertEqual(not_found, ledger_category:history(Db, Alice, ~"invalid")),
    ?assertEqual(not_found, ledger_category:history(Db, Bob, Food)),
    ?assertEqual({error, unknown_category}, ledger_transfer:preview(Db, Bob, Input)),
    ?assertEqual({error, unknown_category}, ledger_transfer:submit(Db, Bob, Input)),
    {ok, Preview} = ledger_transfer:preview(Db, Alice, Input),
    ?assertEqual(#{category_id => Food, cents => 700, delta => 700}, Preview),
    ?assertMatch({error, #{errors := [_ | _]}}, ledger_transfer:submit(Db, Alice, Preview)),
    ?assertMatch({ok, #{cents := 0, entries := []}}, ledger_category:history(Other, Alice, Food)),
    rejected_entry(Db, A, Food),
    ?assertMatch({ok, #{cents := 0, entries := []}}, ledger_category:history(Other, Alice, Food)),

    %% Reserve Alice's owner row on one connection. Even another category
    %% must wait. After commit the old preview would overdraw the account.
    {ok, _} = zev_store:transaction(Db, fun(Tx) ->
        {ok, Owned} = ledger_owner:authorized(Tx, Alice),
        ?assertEqual({error, busy}, ledger_transfer:submit(Other, Alice, Input)),
        {ok, Category} = zev_store:get(Owned, ledger_category, Travel),
        ledger_transfer:move(Owned, #{category => Category, cents => 700, delta => 700})
    end),
    ?assertEqual({error, insufficient_funds}, ledger_transfer:submit(Other, Alice, Input)),
    ?assertMatch({ok, #{cents := 0, entries := []}}, ledger_category:history(Db, Alice, Food)),
    ?assertMatch({ok, #{cents := 700, entries := [#{owner_id := A, cents := 700}]}},
        ledger_category:history(Other, Alice, Travel)),

    %% A valid preview does not survive a permissions change.
    {ok, _} = ledger_transfer:preview(Db, Bob, params(Rent)),
    {ok, Owner} = zev_store:get(Other, ledger_owner, B),
    {ok, _} = zev_store:update(Other, Owner, #{generation => 2}),
    ?assertEqual({error, unauthorized}, ledger_transfer:submit(Db, Bob, params(Rent))),
    ?assertEqual({error, unauthorized}, ledger_category:history(Db, Bob, Rent)),
    ?assertMatch({ok, #{cents := 0, entries := []}}, ledger_category:history(Db, {B, 2}, Rent)),
    {ok, #{cents := 700, delta := 700}} = ledger_transfer:preview(Db, {B, 2}, params(Rent)),
    {ok, #{owner_id := B, cents := 700} = Entry} = ledger_transfer:submit(Db, {B, 2}, params(Rent)),
    {ok, #{cents := 700, entries := [Entry]}} = ledger_category:history(Other, {B, 2}, Rent).

rejected_entry(Db, A, Id) ->
    %% Only opening entries are allowed in this test scope. Prove that the
    %% update ran before the rejected insert, then return the error to abort.
    ?assertEqual({error, forbidden}, zev_store:transaction(Db, fun(Tx) ->
        Owned = zev_store:scope(Tx, #{ledger_category => #{owner_id => A},
            ledger_entry => #{owner_id => A, reason => ~"opening"}}),
        {ok, Cat} = zev_store:get(Owned, ledger_category, Id),
        Result = ledger_transfer:move(Owned, #{category => Cat, cents => 700, delta => 700}),
        {ok, #{cents := 700}} = zev_store:get(Owned, ledger_category, Id),
        Result
    end)).
