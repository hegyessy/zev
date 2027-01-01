-module(zev_http_json_tests).
-include_lib("eunit/include/eunit.hrl").

json_values_test_() ->
    [?_assertEqual({ok, Expected}, zev_http:json_body(request(Body))) ||
        {Body, Expected} <- [
            {~B|{"person":{"name":"Ada"},"tags":["author",null],"active":true}|,
                #{~"person" => #{~"name" => ~"Ada"},
                    ~"tags" => [~"author", null], ~"active" => true}},
            {~B|{}|, #{}},
            {~B|[]|, []},
            {~B|[1,"two",false]|, [1, ~"two", false]},
            {~B|"hello"|, ~"hello"},
            {~B|"\u00e9\ud83d\ude00"|, ~"é😀"},
            {~B|"é😀"|, ~"é😀"},
            {~B|0|, 0},
            {~B|-42|, -42},
            {~B|1.25e2|, 125.0},
            {~B|true|, true},
            {~B|false|, false},
            {~B|null|, null},
            {<<" \t\r\ntrue \t\r\n">>, true},
            {~B|{"key":1,"key":2}|, #{~"key" => 1}}
        ]].

json_content_type_test_() ->
    [?_assertEqual(Expected, zev_http:json_body(request(~B|{}|, ContentType))) ||
        {ContentType, Expected} <- [
            {~"application/json", {ok, #{}}},
            {~"Application/JSON", {ok, #{}}},
            {<<" \tAPPLICATION/JSON \t">>, {ok, #{}}},
            {~"application/json; charset=UTF-8", {ok, #{}}},
            {~"application/json ; charset=iso-8859-1; version=2", {ok, #{}}},
            {<<>>, {error, 415}},
            {~"text/plain", {error, 415}},
            {~"text/json", {error, 415}},
            {~"application/problem+json", {error, 415}},
            {~"application/jsonp", {error, 415}},
            {<<255, "application/json">>, {error, 415}},
            {<<"application/json", 255>>, {error, 415}},
            {<<160, "application/json">>, {error, 415}}
        ]].

json_missing_content_type_test() ->
    ?assertEqual({error, 415},
        zev_http:json_body(#{request => #{body => ~B|{}|, headers => #{}}})).

json_malformed_body_test_() ->
    [?_assertEqual({error, 400}, zev_http:json_body(request(Body))) || Body <- [
        <<>>, <<" \t\r\n">>, ~B|{|, ~B|[1,]|, ~B|{"key":}|,
        ~B|{"key":undefined}|, ~B|NaN|, ~B|01|, ~B|true false|,
        ~B|{}{}|, ~B|"first" "second"|, ~B|true /* comment */|,
        <<"true", 11>>, <<"true", 0>>, <<"true", 255>>,
        <<$", 255, $">>, <<$", 16#C0, 16#AF, $">>,
        <<$", 16#E2, 16#82, $">>, <<$", 16#ED, 16#A0, 16#80, $">>,
        <<$", 0, $">>, ~B|"\uD800"|, ~B|"\uDC00"|,
        ~B|"\uD800\u0041"|, <<"{\"", 255, "\":1}">>
    ]].

json_utf8_ignores_charset_test() ->
    ?assertEqual({ok, ~"é"}, zev_http:json_body(request(~B|"é"|,
        ~"application/json; charset=iso-8859-1"))),
    ?assertEqual({error, 400}, zev_http:json_body(request(<<$", 233, $">>,
        ~"application/json; charset=iso-8859-1"))).

json_body_limits_test() ->
    Value = binary:copy(~"a", 65534),
    AtLimit = <<$", Value/binary, $">>,
    ?assertEqual({ok, Value}, zev_http:json_body(request(AtLimit))),
    ?assertEqual({error, 413}, zev_http:json_body(request(<<AtLimit/binary, $\s>>))),
    ?assertEqual({ok, true}, zev_http:json_body(request(~"true"), #{max_bytes => 4})),
    ?assertEqual({error, 413}, zev_http:json_body(request(~"false"), #{max_bytes => 4})),
    ?assertEqual({error, 400}, zev_http:json_body(request(<<>>), #{max_bytes => 0})),
    ?assertEqual({error, 413}, zev_http:json_body(request(~"0"), #{max_bytes => 0})),
    ?assertEqual({ok, ~"é"}, zev_http:json_body(request(~B|"é"|), #{max_bytes => 4})),
    ?assertEqual({error, 413}, zev_http:json_body(request(~B|"é"|), #{max_bytes => 3})),
    ?assertEqual({ok, Value}, zev_http:json_body(request(AtLimit), #{max_bytes => 65536})),
    Larger = <<$", Value/binary, $a, $">>,
    ?assertEqual({ok, <<Value/binary, $a>>},
        zev_http:json_body(request(Larger), #{max_bytes => 65537})).

json_limit_precedes_media_type_and_decode_test() ->
    ?assertEqual({error, 413}, zev_http:json_body(
        request(binary:copy(<<255>>, 65537), ~"text/plain"))),
    ?assertEqual({error, 413}, zev_http:json_body(
        #{request => #{body => ~"x", headers => #{}}}, #{max_bytes => 0})).

json_invalid_options_test_() ->
    [?_assertError({invalid_option, json_body, _, _}, zev_http:json_body(#{}, Options)) ||
        Options <- [[], undefined, 4, #{max_bytes => -1}, #{max_bytes => 1.0},
            #{max_bytes => infinity}, #{max_bytes => ~"4"}, #{unknown => 1},
            #{max_bytes => 4, unknown => 1}]].

json_object_keys_remain_binaries_test() ->
    Key = ~"zev_json_untrusted_key_200_572db602",
    ?assertError(badarg, binary_to_existing_atom(Key, utf8)),
    Body = iolist_to_binary(json:encode(#{Key => #{Key => true}})),
    ?assertEqual({ok, #{Key => #{Key => true}}}, zev_http:json_body(request(Body))),
    ?assertError(badarg, binary_to_existing_atom(Key, utf8)).

request(Body) -> request(Body, ~"application/json").
request(Body, ContentType) ->
    #{request => #{body => Body, headers => #{~"content-type" => ContentType}}}.
