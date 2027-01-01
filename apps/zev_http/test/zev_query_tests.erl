-module(zev_query_tests).
-include_lib("eunit/include/eunit.hrl").

parsing_test() ->
    ?assertEqual({ok, #{}}, zev_query:parse(<<>>)),
    ?assertEqual({ok, #{<<"q">> => <<"Ada Lovelace">>, <<"flag">> => <<>>,
        <<"empty">> => <<>>, <<"once">> => <<"%20">>, <<"plus">> => <<"+">>}},
        zev_query:parse(<<"q=Ada+Lovelace&flag&empty=&once=%2520&plus=%2B">>)),
    ?assertEqual({ok, #{<<"q">> => <<"Éva"/utf8>>}}, zev_query:parse(<<"q=%C3%89va">>)),
    ?assertEqual({ok, #{<<>> => <<>>}}, zev_query:parse(<<"=">>)),
    ?assertEqual({ok, #{<<"a[b]">> => <<"1">>}}, zev_query:parse(<<"a%5Bb%5D=1">>)).

duplicates_test() ->
    ?assertEqual({error, duplicate_key}, zev_query:parse(<<"q=one&%71=two">>)),
    ?assertEqual({ok, #{<<"q">> => [<<"one">>, <<"two">>], <<"x">> => [<<>>]}},
        zev_query:parse(<<"q=one&%71=two&x">>, #{duplicates => list})).

literal_field_text_test() ->
    Query = ~"q=R%26%23D&numeric=%26%2377%3B&hex=%26%23x41%3B&named=%26amp%3B&plus=%2B+%2520&equal=a=b",
    Expected = #{~"q" => ~"R&#D", ~"numeric" => ~"&#77;", ~"hex" => ~"&#x41;",
        ~"named" => ~"&amp;", ~"plus" => ~"+ %20", ~"equal" => ~"a=b"},
    ?assertEqual({ok, Expected}, zev_query:parse(Query)),
    ?assertEqual({ok, Expected}, zev_query:parse_form(Query)),
    ?assertEqual({ok, #{~"&#65;" => [~"first", ~"second"]}},
        zev_query:parse(~"%26%2365%3B=first&%26%2365%3B=second", #{duplicates => list})),
    ?assertEqual({error, malformed}, zev_query:parse_form(~"flag")),
    ?assertEqual({error, malformed}, zev_query:parse_form(~"a&&b&")).

%% A leading, trailing or doubled `&` holds no pair. Hand-built URLs and some
%% clients send one; it must not invent an empty key or collide with another.
empty_pairs_test_() ->
    A = #{~"a" => ~"1"}, AB = A#{~"b" => ~"2"},
    [?_assertEqual({Input, {ok, Expected}}, {Input, Parse(Input)}) ||
        Parse <- [fun zev_query:parse/1, fun zev_query:parse_form/1],
        {Input, Expected} <- [{~"a=1&", A}, {~"&a=1", A}, {~"a=1&&b=2", AB},
            {~"&&a=1&&&b=2&&", AB}, {~"&", #{}}, {~"&&", #{}}]] ++
    [?_assertEqual({ok, #{~"a" => <<>>, ~"b" => <<>>}}, zev_query:parse(~"a&&b&")),
     ?_assertEqual({ok, #{~"a" => [~"1", ~"2"]}},
        zev_query:parse(~"&a=1&&a=2&", #{duplicates => list})),
     %% Real keys keep every rule: `=` is a pair with an empty key.
     ?_assertEqual({ok, #{<<>> => <<>>, ~"a" => ~"1"}}, zev_query:parse(~"a=1&=")),
     ?_assertEqual({error, duplicate_key}, zev_query:parse(~"=&a=1&=")),
     ?_assertEqual({error, duplicate_key}, zev_query:parse(~"a=1&&a=2&")),
     ?_assertEqual({error, duplicate_key}, zev_query:parse_form(~"a=1&&a=2&")),
     ?_assertEqual({error, malformed}, zev_query:parse(~"a=1&&b=%")),
     %% The field limit counts `&`-separated pieces before any is decoded.
     ?_assertEqual({error, too_many_fields}, zev_query:parse(~"a=1&", #{max_fields => 1})),
     ?_assertEqual({ok, #{~"a" => ~"1"}}, zev_query:parse(~"a=1&", #{max_fields => 2})),
     ?_assertEqual({error, too_large}, zev_query:parse(~"a=1&", #{max_bytes => 3}))].

malformed_test_() ->
    [?_assertEqual({error, malformed}, zev_query:parse(Q)) || Q <-
        [<<"q=%">>, <<"q=%0">>, <<"q=%GG">>, <<"q=%FF">>, <<"q=", 255>>, <<"%FF=x">>]].

limits_test() ->
    ?assertEqual({ok, #{<<"a">> => <<>>}}, zev_query:parse(<<"a">>, #{max_bytes => 1, max_fields => 1})),
    ?assertEqual({error, too_large}, zev_query:parse(<<"a=">>, #{max_bytes => 1})),
    ?assertEqual({error, too_many_fields}, zev_query:parse(<<"a&b">>, #{max_fields => 1})),
    ?assertEqual({error, too_many_fields}, zev_query:parse(<<"a&">>, #{max_fields => 1})),
    ?assertEqual({ok, #{}}, zev_query:parse(<<>>, #{max_fields => 0, max_bytes => 0})),
    ?assertEqual({error, too_large}, zev_query:parse(binary:copy(<<"a">>, 8193))),
    ?assertError({invalid_option, query, options, {unknown_keys, [typo]}},
        zev_query:parse(<<>>, #{typo => 1})),
    ?assertError({invalid_option, query, duplicates, expected_reject_or_list},
        zev_query:parse(<<>>, #{duplicates => first})),
    ?assertError({invalid_option, query, max_fields, expected_nonnegative_integer},
        zev_query:parse(<<>>, #{max_fields => -1})).

http_wrapper_test() ->
    Ctx = #{request => #{query_string => <<"q=Ada">>}},
    ?assertEqual({ok, #{<<"q">> => <<"Ada">>}}, zev_http:query(Ctx)),
    ?assertEqual({error, 414}, zev_http:query(Ctx, #{max_bytes => 1})),
    ?assertEqual({error, 400}, zev_http:query(Ctx, #{max_fields => 0})),
    ?assertEqual({ok, #{}}, zev_http:query(#{request => #{}})),
    ?assertEqual({ok, #{<<"q">> => <<"Ada">>}},
        zev_http:query(#{request => #{query_string => <<"q=Ada&">>}})),
    ?assertEqual({ok, #{<<"q">> => <<"Ada">>, <<"page">> => <<"2">>}},
        zev_http:query(#{request => #{query_string => <<"&q=Ada&&page=2&">>}})).
