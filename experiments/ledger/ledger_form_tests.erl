-module(ledger_form_tests).
-include_lib("eunit/include/eunit.hrl").

params() ->
    #{~"direction" => ~"to_category", ~"category_id" => ~"007", ~"amount" => ~"15.50"}.

transfer_test() ->
    Input = params(),
    Form = ledger_form:transfer(Input#{~"owner_id" => ~"999", ~"cents" => ~"1"}),
    ?assertEqual(#{direction => ~"to_category", category_id => 7, cents => 1550},
        maps:get(attributes, Form)),
    ?assertEqual([], maps:get(errors, Form)),
    ?assertEqual(Input, maps:get(values, ledger_form:transfer_data(Form))),
    [?assertMatch(#{attributes := #{cents := Cents}, errors := []},
        ledger_form:transfer(Input#{~"amount" := Text}))
        || {Text, Cents} <- [{~"1", 100}, {~"1.2", 120}, {~"0.01", 1}, {~"999999999.99", 99999999999}]].

invalid_amount_test() ->
    [begin
        Form = ledger_form:transfer((params())#{~"amount" := Bad}),
        ?assertNot(maps:is_key(cents, maps:get(attributes, Form))),
        ?assertMatch(#{values := #{~"amount" := Bad},
            field_errors := #{~"amount" := [#{code := invalid_amount}]}}, ledger_form:transfer_data(Form))
    end || Bad <- [<<>>, ~"0.00", ~"-1", ~" 1", ~"1.234", ~"1e2", ~"1000000000", ~"1\n"]].

bad_fields_test() ->
    Input = params(),
    [?assertMatch(#{errors := [#{path := [category_id], code := invalid_category}]},
        ledger_form:transfer(Input#{~"category_id" := Bad}))
        || Bad <- [~"0", ~"-1", ~"9223372036854775808"]],
    Repeated = [~"1", ~"2"],
    Form = ledger_form:transfer(Input#{~"direction" := ~"other", ~"amount" := Repeated}),
    ?assertMatch(#{values := #{~"amount" := Repeated}}, Form),
    ?assertMatch(#{values := #{~"amount" := <<>>}, field_errors := #{
        ~"amount" := [#{code := expected_binary}], ~"direction" := [#{code := invalid_direction}]}},
        ledger_form:transfer_data(Form)).

goal_test() ->
    Date = #{~"goal_date" => ~"2028-02-29"},
    ?assertEqual(#{}, maps:get(attributes, ledger_form:goal(#{}))),
    ?assertEqual(#{goal_date => null}, maps:get(attributes, ledger_form:goal(#{~"goal_date" => <<>>}))),
    ?assertMatch(#{errors := [#{path := [cents], code := missing_goal}]}, ledger_form:goal(Date)),
    ?assertMatch(#{errors := [#{code := invalid_amount}]}, ledger_form:goal(Date#{~"amount" => ~"0"})),
    ?assertMatch(#{errors := [#{code := invalid_date}]}, ledger_form:goal(#{~"goal_date" => ~"2027-02-29"})),
    ?assertMatch(#{attributes := #{goal_date := {2028,2,29}, cents := 1550}, errors := []},
        ledger_form:goal(Date#{~"amount" => ~"15.50"})).
