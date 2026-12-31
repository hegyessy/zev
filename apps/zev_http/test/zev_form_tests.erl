-module(zev_form_tests).
-include_lib("eunit/include/eunit.hrl").

fields() -> [{~"title", title, text}, {~"age", age, integer}, {~"active", active, boolean},
    {~"note", note, {nullable, text}}, {~"score", score, {nullable, integer}},
    {~"maybe", optional_active, {nullable, boolean}}].

casts_only_declared_fields_and_retains_exact_values_test() ->
    Text = <<(~"  <Zoë> ")/binary, 101, 204, 129, 10>>,
    Input = #{~"title" => Text, ~"age" => ~"-0007", ~"active" => ~"false",
        ~"note" => <<>>, ~"score" => ~"0012", ~"maybe" => ~"true",
        ~"owner_id" => ~"forged-owner", ~"csrf" => ~"token", ~"revision" => ~"old"},
    Form = zev_form:cast(fields(), Input),
    ?assertEqual(#{title => Text, age => -7, active => false, note => null, score => 12, optional_active => true},
        maps:get(attributes, Form)),
    ?assertEqual(maps:without([~"owner_id", ~"csrf", ~"revision"], Input), maps:get(values, Form)),
    ?assertEqual([], maps:get(errors, Form)),
    Data = zev_form:data(fields(), Form),
    ?assertEqual(Text, maps:get(~"title", maps:get(values, Data))),
    ?assertEqual(~"-0007", maps:get(~"age", maps:get(values, Data))),
    ?assertEqual(#{true => false, false => true, unset => false, invalid => false},
        maps:get(~"active", maps:get(selected, Data))).

complete_missing_and_partial_missing_are_distinct_test() ->
    Complete = zev_form:cast(fields(), #{}),
    ?assertEqual(#{title => <<>>, note => null, score => null, optional_active => null}, maps:get(attributes, Complete)),
    ?assertEqual(#{}, maps:get(values, Complete)),
    ?assertEqual([issue(age, invalid_type), issue(active, invalid_type)], maps:get(errors, Complete)),
    Partial = zev_form:cast(fields(), #{}, #{partial => true}),
    ?assertEqual(#{attributes => #{}, values => #{}, errors => []}, Partial),
    Submitted = zev_form:cast(fields(), #{~"age" => ~"12", ~"active" => <<>>}, #{partial => true}),
    ?assertEqual(#{age => 12}, maps:get(attributes, Submitted)),
    ?assertEqual([issue(active, invalid_type)], maps:get(errors, Submitted)),
    ?assertEqual(#{~"age" => ~"12", ~"active" => <<>>}, maps:get(values, Submitted)),
    ?assertEqual(true, maps:get(invalid, selection(~"active", zev_form:data(fields(), Complete)))).

blank_is_not_trimmed_or_a_required_constraint_test() ->
    Input = #{~"title" => <<>>, ~"age" => <<>>, ~"active" => <<>>,
        ~"note" => <<>>, ~"score" => <<>>, ~"maybe" => <<>>},
    Form = zev_form:cast(fields(), Input),
    ?assertEqual(#{title => <<>>, note => null, score => null, optional_active => null}, maps:get(attributes, Form)),
    ?assertEqual([issue(age, invalid_type), issue(active, invalid_type)], maps:get(errors, Form)),
    Spaces = zev_form:cast([{~"note", note, {nullable, text}}, {~"age", age, {nullable, integer}}],
        #{~"note" => ~"  ", ~"age" => ~"  "}),
    ?assertEqual(#{note => ~"  "}, maps:get(attributes, Spaces)),
    ?assertEqual([issue(age, invalid_type)], maps:get(errors, Spaces)).

decimal_integer_and_boolean_vocabulary_test() ->
    [begin
        Form = zev_form:cast([{~"n", age, integer}], #{~"n" => Raw}),
        ?assertEqual(#{age => Expected}, maps:get(attributes, Form)),
        ?assertEqual([], maps:get(errors, Form)),
        ?assertEqual(#{~"n" => Raw}, maps:get(values, Form))
    end || {Raw, Expected} <- [{~"0", 0}, {~"-0", 0}, {~"00042", 42}, {~"-42", -42}]],
    [begin
        Form = zev_form:cast([{~"n", age, integer}], #{~"n" => Raw}),
        ?assertEqual([issue(age, invalid_type)], maps:get(errors, Form))
    end || Raw <- [<<>>, ~"-", ~"+1", ~" 1", ~"1 ", ~"1.0", ~"1e2", ~"0xff", ~"١", ~"12\n"]],
    [begin
        Form = zev_form:cast([{~"b", active, boolean}], #{~"b" => Raw}),
        ?assertEqual(#{active => Expected}, maps:get(attributes, Form))
    end || {Raw, Expected} <- [{~"true", true}, {~"false", false}]],
    [begin
        Form = zev_form:cast([{~"b", active, boolean}], #{~"b" => Raw}),
        ?assertEqual([issue(active, invalid_type)], maps:get(errors, Form)),
        ?assertEqual(#{true => false, false => false, unset => false, invalid => true},
            selection(~"b", zev_form:data([{~"b", active, boolean}], Form)))
    end || Raw <- [<<>>, ~"TRUE", ~"False", ~"on", ~"off", ~"0", ~"1", ~" true"]].

malformed_values_remain_raw_but_are_not_presentation_text_test() ->
    Decl = [{~"active", active, boolean}],
    [begin
        Form = zev_form:cast(Decl, #{~"active" => Raw}),
        ?assertEqual(#{}, maps:get(attributes, Form)),
        ?assertEqual(#{~"active" => Raw}, maps:get(values, Form)),
        ?assertEqual([issue(active, expected_binary)], maps:get(errors, Form)),
        Data = zev_form:data(Decl, Form),
        ?assertEqual(#{~"active" => <<>>}, maps:get(values, Data)),
        ?assertEqual(true, maps:get(invalid, selection(~"active", Data)))
    end || Raw <- [true, null, 12, [], [~"true", ~"false"], #{filename => ~"file.txt"}]],
    [begin
        Form = zev_form:cast(Decl, #{~"active" => Raw}),
        ?assertEqual([issue(active, invalid_utf8)], maps:get(errors, Form)),
        ?assertEqual(#{~"active" => Raw}, maps:get(values, Form)),
        ?assertEqual(#{~"active" => <<>>}, maps:get(values, zev_form:data(Decl, Form)))
    end || Raw <- [<<255>>, <<195>>]],
    [begin
        Form = zev_form:cast(fields(), Input),
        ?assertEqual(#{attributes => #{}, values => #{}, errors => [#{path => [], code => expected_map}]}, Form),
        ?assertEqual([#{path => [], code => expected_map}], maps:get(errors, zev_form:data(fields(), Form)))
    end || Input <- [false, [], ~"title=raw", [{~"title", ~"raw"}]]].

initial_values_preserve_types_and_do_not_validate_a_submission_test() ->
    Native = #{title => ~"<Ada>", age => -12, active => true,
        note => null, score => null, optional_active => false, owner_id => ~"private"},
    Form = zev_form:values(fields(), Native),
    ?assertEqual(maps:remove(owner_id, Native), maps:get(attributes, Form)),
    ?assertEqual(#{~"title" => ~"<Ada>", ~"age" => ~"-12", ~"active" => ~"true",
        ~"note" => <<>>, ~"score" => <<>>, ~"maybe" => ~"false"}, maps:get(values, Form)),
    ?assertEqual([], maps:get(errors, Form)),
    New = zev_form:values(fields(), #{}),
    ?assertEqual(#{attributes => #{}, values => #{}, errors => []}, New),
    Data = zev_form:data(fields(), New),
    ?assertEqual(false, maps:get(invalid, selection(~"active", Data))),
    ?assertEqual(true, maps:get(false, selection(~"active", Data))),
    ?assertEqual(true, maps:get(unset, selection(~"maybe", Data))),
    ?assertEqual(false, maps:get(invalid, selection(~"maybe", Data))),
    ?assertEqual(<<>>, maps:get(~"title", maps:get(values, Data))).

field_errors_follow_attribute_names_and_preserve_input_test() ->
    Decl = [{~"display-name", title, text}, {~"enabled", active, boolean}],
    Raw = #{~"display-name" => ~"<unchanged>", ~"enabled" => ~"not-a-boolean"},
    Form = zev_form:cast(Decl, Raw),
    Issues = [issue(title, not_allowed), #{path => [title, 0], code => invalid_type},
        issue(revision, required), #{path => [], code => rule_failed}],
    Data = zev_form:data(Decl, Form#{errors => Issues}),
    ?assertEqual(Raw, maps:get(values, Data)),
    ?assertEqual(Issues, maps:get(errors, Data)),
    ?assertEqual([issue(title, not_allowed), #{path => [title, 0], code => invalid_type}],
        maps:get(~"display-name", maps:get(field_errors, Data))),
    ?assertEqual([], maps:get(~"enabled", maps:get(field_errors, Data))),
    ?assertEqual(true, maps:get(invalid, selection(~"enabled", Data))),
    ?assertEqual(Raw, maps:get(values, Form)).

wire_names_and_unknown_input_never_become_atoms_test() ->
    Wire = <<"form-wire-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
    Unknown = <<Wire/binary, "-protected">>,
    ?assertError(badarg, binary_to_existing_atom(Wire)),
    ?assertError(badarg, binary_to_existing_atom(Unknown)),
    Decl = [{Wire, active, boolean}],
    Form = zev_form:cast(Decl, #{Wire => ~"false", Unknown => #{secret => ~"ignored"}, active => true}),
    ?assertEqual(#{active => false}, maps:get(attributes, Form)),
    ?assertEqual(#{Wire => ~"false"}, maps:get(values, Form)),
    ?assertEqual(true, maps:get(false, selection(Wire, zev_form:data(Decl, Form)))),
    ?assertError(badarg, binary_to_existing_atom(Wire)),
    ?assertError(badarg, binary_to_existing_atom(Unknown)).

programming_errors_use_value_free_form_options_test() ->
    Secret = ~"secret-declaration-value",
    Cases = [
        {fun() -> zev_form:cast(false, #{}) end, fields, expected_list},
        {fun() -> zev_form:cast([bad], #{}) end, fields, expected_field_declaration},
        {fun() -> zev_form:cast([{<<>>, title, text}], #{}) end, fields, invalid_wire_name},
        {fun() -> zev_form:cast([{<<255>>, title, text}], #{}) end, fields, invalid_wire_name},
        {fun() -> zev_form:cast([{Secret, Secret, text}], #{}) end, fields, expected_attribute_atom},
        {fun() -> zev_form:cast([{~"x", title, Secret}], #{}) end, fields, invalid_kind},
        {fun() -> zev_form:cast([{~"x", title, {nullable, {nullable, text}}}], #{}) end, fields, invalid_kind},
        {fun() -> zev_form:cast([{~"x", title, text}, {~"x", age, integer}], #{}) end, fields, duplicate_wire},
        {fun() -> zev_form:cast([{~"x", title, text}, {~"y", title, text}], #{}) end, fields, duplicate_attribute},
        {fun() -> zev_form:cast([{~"x", title, text} | bad], #{}) end, fields, expected_list},
        {fun() -> zev_form:cast([], #{}, Secret) end, options, expected_map},
        {fun() -> zev_form:cast([], #{}, #{partial => Secret}) end, partial, expected_boolean},
        {fun() -> zev_form:cast([], #{}, #{typo => Secret}) end, options, {unknown_keys, [typo]}},
        {fun() -> zev_form:values(fields(), Secret) end, attributes, expected_map},
        {fun() -> zev_form:values([{~"x", age, integer}], #{age => Secret}) end, attributes, invalid_type},
        {fun() -> zev_form:values([{~"x", title, text}], #{title => <<255>>}) end, attributes, invalid_utf8},
        {fun() -> zev_form:data(fields(), Secret) end, data, expected_form},
        {fun() -> zev_form:data(fields(), #{values => Secret, errors => []}) end, values, expected_map},
        {fun() -> zev_form:data(fields(), #{values => #{}, errors => [issue(title, bad) | invalid]}) end,
            errors, expected_issues}
    ],
    [try Call() of _ -> error(expected_exception)
        catch error:Reason:Stack ->
            ?assertEqual({invalid_option, form, Key, Expected}, Reason),
            ?assertEqual(nomatch, binary:match(term_to_binary({Reason, Stack}), Secret))
        end || {Call, Key, Expected} <- Cases].

issue(Attribute, Code) -> #{path => [Attribute], code => Code}.
selection(Wire, Data) -> maps:get(Wire, maps:get(selected, Data)).
