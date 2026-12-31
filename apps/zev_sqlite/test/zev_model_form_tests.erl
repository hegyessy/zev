-module(zev_model_form_tests).
-include_lib("eunit/include/eunit.hrl").

defaults_test() ->
    Fields = [title, available],
    Initial = zev_model_form:bind(library_book, Fields, #{}),
    ?assertEqual(#{title => <<>>, available => ~"true"}, maps:get(values, Initial)),
    ?assertEqual(#{title => required}, maps:get(errors, Initial)),
    Form = fun(V) -> zev_model_form:bind(library_book, Fields, #{~"title" => ~"雪", ~"available" => V}) end,
    ?assertMatch(#{submitted := #{title := ~"雪", available := false}}, Form(~"false")),
    ?assertMatch(#{errors := #{available := required}}, Form(<<>>)),
    [?assertMatch(#{errors := #{available := invalid_type}}, Form(V))
        || V <- [~"on", ~"FALSE", true, null]],
    ?assertMatch(#{errors := #{title := blank}}, library:book_form(library_book, #{~"title" => <<>>})),
    ?assertMatch(#{errors := #{title := invalid_type}, values := #{title := <<>>}},
        library:book_form(library_book, #{~"title" => <<255>>})).

loan_form_test() ->
    Fields = [book_id, member_id, issued_at, due, returned],
    Params = #{~"book_id" => ~"001", ~"member_id" => ~"2", ~"due" => ~"2024-03-05",
               ~"issued_at" => ~"2024-02-29T11:25:01Z", ~"returned" => <<>>},
    Bind = fun(P) -> zev_model_form:bind(library_loan, Fields, P) end,
    #{submitted := Values, errors := Errors, values := Display} = Bind(Params),
    ?assertEqual(#{}, Errors),
    ?assertEqual(#{book_id => 1, member_id => 2, due => {2024,3,5}, returned => null,
                   issued_at => {{2024,2,29},{11,25,1}}}, Values),
    ?assertEqual(~"001", maps:get(book_id, Display)),
    ?assertMatch(#{errors := #{returned := before_checkout}},
        Bind(Params#{~"returned" := ~"2024-02-28"})),
    ?assertMatch(#{errors := #{member_id := invalid_reference}}, Bind(Params#{~"member_id" := ~"0"})),
    [?assertMatch(#{errors := #{book_id := invalid_type}}, Bind(Params#{~"book_id" := Bad}))
        || Bad <- [~"2.0", ~"9223372036854775808", binary:copy(~"1", 1000)]],
    [?assertMatch(#{errors := #{issued_at := invalid_type}, values := #{issued_at := Bad}},
                   Bind(Params#{~"issued_at" := Bad}))
        || Bad <- [~"2023-02-29T11:25:01Z", ~"2024-02-29T24:00:00Z", ~"2024-02-29T11:25:01"]].
