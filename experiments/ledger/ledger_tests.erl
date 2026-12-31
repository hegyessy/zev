-module(ledger_tests).
-include_lib("eunit/include/eunit.hrl").

owner(Db, Available) ->
    {ok, Owner} = zev_store:create(Db, ledger_owner, #{main_cents => Available}),
    Owner.

category(Db, Owner, Cents) ->
    {ok, Cat} = zev_store:create(Db, ledger_category, #{owner_id => Owner, cents => Cents}),
    Cat.

empty_destinations(Db) ->
    [?assertEqual({ok, []}, zev_store:all(Db, M))
        || M <- [ledger_bank, ledger_entry, ledger_opening]].

opening_test() ->
    zev_store:temporary(ledger_owner:models(), fun(Db) ->
        #{id := A} = owner(Db, 7500),
        #{id := B} = owner(Db, 300),
        #{id := Food} = category(Db, A, 2500),
        #{id := Rent} = category(Db, B, 700),
        #{id := Travel} = category(Db, A, 0),
        {ok, Plan} = ledger_opening:plan(Db),
        ?assertMatch(#{owners := [#{bank_cents := 10000}, #{bank_cents := 1000}]}, Plan),
        empty_destinations(Db),
        {ok, Marker} = ledger_opening:apply(Db, Plan),
        ?assertMatch(#{owners := 2, name := ~"ledger.opening_balances.v1"}, Marker),
        ?assertEqual({error, already_applied}, ledger_opening:apply(Db, Plan)),
        ?assertEqual({error, already_applied}, ledger_opening:plan(Db)),
        ?assertEqual({ok, [Marker]}, zev_store:all(Db, ledger_opening)),
        {ok, [#{main_cents := 0}, #{main_cents := 0}]} = zev_store:all(Db, ledger_owner),
        {ok, [#{owner_id := A, id := First, cents := 10000},
              #{owner_id := B, id := Second, cents := 1000}]} = zev_store:all(Db, ledger_bank),
        {ok, [#{owner_id := A, bank_id := First, category_id := null, cents := 10000},
              #{owner_id := A, bank_id := null, category_id := Food, cents := 2500},
              #{owner_id := A, bank_id := null, category_id := Travel, cents := 0},
              #{owner_id := B, bank_id := Second, category_id := null, cents := 1000},
              #{owner_id := B, bank_id := null, category_id := Rent, cents := 700}]} =
            zev_store:all(Db, ledger_entry, #{where => #{reason => ~"opening"}})
    end).

stale_test() ->
    zev_store:temporary(ledger_owner:models(), fun(Db) ->
        #{id := Id} = Owner = owner(Db, 7500),
        Cat = category(Db, Id, 2500),
        {ok, Plan} = ledger_opening:plan(Db),
        {ok, Edited} = zev_store:update(Db, Cat, #{cents => 1}),
        {ok, _} = zev_store:update(Db, Edited, #{cents => 2500}),
        ?assertEqual({error, stale_plan}, ledger_opening:apply(Db, Plan)),
        {ok, Next} = ledger_opening:plan(Db),
        owner(Db, 0),
        ?assertEqual({error, stale_plan}, ledger_opening:apply(Db, Next)),
        empty_destinations(Db),
        ?assertEqual({ok, Owner}, zev_store:get(Db, ledger_owner, Id)),
        {ok, Last} = ledger_opening:plan(Db),
        {ok, Bank} = zev_store:create(Db, ledger_bank, #{owner_id => Id, cents => 5}),
        ?assertEqual({error, existing_balances}, ledger_opening:apply(Db, Last)),
        ?assertEqual({error, existing_balances}, ledger_opening:plan(Db)),
        ?assertEqual({ok, [Bank]}, zev_store:all(Db, ledger_bank)),
        ?assertEqual({ok, []}, zev_store:all(Db, ledger_opening))
    end).

rollback_test() ->
    zev_store:temporary(ledger_owner:models(), fun(Db) ->
        First = owner(Db, 7500),
        %% Only the second owner's computed total exceeds a signed 64-bit column.
        #{id := Id} = Second = owner(Db, 9223372036854775807),
        Cat = category(Db, Id, 1),
        {ok, Plan} = ledger_opening:plan(Db),
        ?assertEqual({error, {validation, #{cents => invalid_type}}}, ledger_opening:apply(Db, Plan)),
        empty_destinations(Db),
        ?assertEqual({ok, [First, Second]}, zev_store:all(Db, ledger_owner)),
        {ok, _} = zev_store:update(Db, Cat, #{cents => 0}),
        {ok, Fresh} = ledger_opening:plan(Db),
        ?assertMatch({ok, #{owners := 2}}, ledger_opening:apply(Db, Fresh))
    end).

transfer_test() ->
    zev_store:temporary(ledger_owner:models(), fun(Db) ->
        #{id := A} = owner(Db, 7500),
        #{id := B} = owner(Db, 50000),
        #{id := Food} = category(Db, A, 2500),
        {ok, Plan} = ledger_opening:plan(Db),
        {ok, _} = ledger_opening:apply(Db, Plan),
        Params = #{~"direction" => ~"to_category", ~"category_id" => integer_to_binary(Food),
                   ~"amount" => ~"15.50", ~"owner_id" => integer_to_binary(A)},
        Preview = ledger_form:transfer(Params),
        ?assertMatch(#{attributes := #{cents := 1550}, errors := []}, Preview),
        Submit = fun(P) -> ledger_transfer:submit(Db, {A, 1}, P) end,
        ?assertMatch({error, #{errors := [_ | _]}}, Submit(Preview)),
        ?assertEqual({error, unknown_category}, ledger_transfer:submit(Db, {B, 1}, Params)),
        ?assertEqual({error, insufficient_funds},
            Submit(Params#{~"direction" := ~"to_main", ~"amount" := ~"25.01"})),
        ?assertEqual({error, insufficient_funds}, Submit(Params#{~"amount" := ~"75.01"})),
        ?assertMatch({ok, #{owner_id := A, cents := 7500}}, Submit(Params#{~"amount" := ~"75"})),
        ?assertEqual({error, insufficient_funds}, Submit(Params)),
        ?assertMatch({ok, #{owner_id := A, cents := -1550}}, Submit(Params#{~"direction" := ~"to_main"})),
        {ok, Current} = zev_store:get(Db, ledger_owner, A),
        {ok, _} = zev_store:update(Db, Current, #{generation => 2}),
        ?assertEqual({error, unauthorized}, Submit(Params)),
        {ok, #{cents := 8450}} = zev_store:get(Db, ledger_category, Food),
        {ok, [#{cents := 10000}]} = zev_store:all(Db, ledger_bank, #{where => #{owner_id => A}}),
        {ok, [#{category_id := Food, cents := 7500}, #{category_id := Food, cents := -1550}]} =
            zev_store:all(Db, ledger_entry, #{where => #{reason => ~"transfer"}})
    end).
