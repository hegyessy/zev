-module(zev_http_tests).
-include_lib("eunit/include/eunit.hrl").

middleware_order_test() ->
    Outer = fun(Req, Next) -> [outer, Next(Req), outer_done] end,
    Inner = fun(Req, Next) -> [inner, Next(Req), inner_done] end,
    Handler = fun(_) -> handler end,
    Pipeline = zev_http:pipeline([Outer, Inner], Handler),
    ?assertEqual([outer, [inner, handler, inner_done], outer_done], Pipeline(#{})).

short_circuit_test() ->
    Stop = fun(_, _) -> zev_http:text(401, <<"No">>) end,
    Handler = fun(_) -> error(should_not_run) end,
    Pipeline = zev_http:pipeline([Stop], Handler),
    ?assertMatch(#{status := 401}, Pipeline(#{})).

explicit_request_state_test() ->
    Middleware = fun(Req, Next) -> Next(zev_http:assign(user, alice, Req)) end,
    Handler = fun(#{state := #{user := User}}) -> User end,
    Pipeline = zev_http:pipeline([Middleware], Handler),
    ?assertEqual(alice, Pipeline(#{state => #{}})).

form_parsing_test_() ->
    [?_assertEqual(Expected, zev_http:form(#{request => #{body => Body,
        headers => #{<<"content-type">> => <<"application/x-www-form-urlencoded; charset=UTF-8">>}}})) ||
        {Body, Expected} <- [
            {<<"name=Ada+Lovelace&team=R%26D">>, {ok, #{<<"name">> => <<"Ada Lovelace">>, <<"team">> => <<"R&D">>}}},
            {<<"name=a&name=b">>, {error, 400}},
            {<<"name=a&%6Eame=b">>, {error, 400}},
            {<<"name=%">>, {error, 400}},
            {<<"name=%0">>, {error, 400}},
            {<<"na%me=Ada">>, {error, 400}},
            {<<"name=%GG">>, {error, 400}},
            {<<"name=%FF">>, {error, 400}},
            {<<>>, {ok, #{}}},
            {<<"name=">>, {ok, #{<<"name">> => <<>>}}},
            {<<"name">>, {error, 400}},
            {<<"name=%2520">>, {ok, #{<<"name">> => <<"%20">>}}},
            {binary:copy(<<"x">>, 65537), {error, 413}}
        ]].

form_limits_test() ->
    Parse = fun(Body) -> zev_http:form(#{request => #{body => Body,
        headers => #{<<"content-type">> => <<"application/x-www-form-urlencoded">>}}}) end,
    Fields = [<<"f", (integer_to_binary(N))/binary, "=v">> || N <- lists:seq(1, 128)],
    ?assertMatch({ok, _}, Parse(iolist_to_binary(lists:join(<<"&">>, Fields)))),
    ?assertEqual({error, 400}, Parse(iolist_to_binary(lists:join(<<"&">>, [<<"extra=v">> | Fields])))),
    Value = binary:copy(<<"a">>, 65534),
    ?assertEqual({ok, #{<<"x">> => Value}}, Parse(<<"x=", Value/binary>>)).

form_content_type_test() ->
    ?assertEqual({error, 415}, zev_http:form(#{request => #{body => <<>>, headers => #{}}})).

redirect_test() ->
    ?assertMatch(#{status := 303, headers := #{<<"location">> := <<"/members/1">>}, body := <<>>},
        zev_http:redirect(<<"/members/1">>)),
    ?assertError(invalid_response_header, zev_http:redirect(<<"/\r\nx: injected">>)).

cookie_validation_test() ->
    Response = zev_http:text(<<"ok">>),
    ?assertMatch(#{cookies := #{<<"csrf">> := {<<"token">>, #{http_only := true}}}},
        zev_http:cookie(<<"csrf">>, <<"token">>, #{http_only => true}, Response)),
    ?assertError(invalid_cookie, zev_http:cookie(<<"csrf">>, <<"value; injected">>, #{}, Response)),
    ?assertError(invalid_cookie_option,
        zev_http:cookie(<<"csrf">>, <<"token">>, #{path => <<"/; injected">>}, Response)),
    ?assertError(invalid_response_header, zev_http:header(<<"set-cookie">>, <<"x=y">>, Response)).

json_escapes_untrusted_text_test() ->
    Data = #{<<"message">> => <<"hello\"\n<script>">>},
    #{body := Body} = zev_http:json(Data),
    ?assertEqual(Data, json:decode(iolist_to_binary(Body))).

invalid_headers_test_() ->
    [?_assertError(invalid_response_header, zev_http:response(200, #{Name => Value}, <<>>)) ||
        {Name, Value} <- [{<<"x-test">>, <<"ok\r\ninjected: true">>},
            {<<"X-Test">>, <<"ok">>}, {<<"x test">>, <<"ok">>},
            {<<"x-test">>, <<0>>}, {<<"content-length">>, <<"5">>},
            {<<"transfer-encoding">>, <<"chunked">>}, {<<"connection">>, <<"close">>}]].

header_bytes_test() ->
    Response = zev_http:text(~"ok"),
    Token = "abcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~",
    lists:foreach(fun(C) ->
        Name = <<"x-", C, "-id">>,
        Value = <<"a", C, "b">>,
        case lists:member(C, Token) of
            true -> ?assertMatch(#{headers := #{Name := <<>>}}, zev_http:header(Name, <<>>, Response));
            false -> ?assertError(invalid_response_header, zev_http:header(Name, <<>>, Response))
        end,
        case C =:= 9 orelse (C >= 32 andalso C =/= 127) of
            true -> ?assertMatch(#{headers := #{~"x" := Value}}, zev_http:header(~"x", Value, Response));
            false -> ?assertError(invalid_response_header, zev_http:header(~"x", Value, Response))
        end
    end, lists:seq(0, 255)).

header_validates_existing_response_test() ->
    Add = fun(Response) -> zev_http:header(~"x-test", ~"ok", Response) end,
    Response = zev_http:text(~"body"),
    ?assertError(body_not_allowed, Add(Response#{status := 204})),
    ?assertError(invalid_cookie, Add(Response#{cookies => #{~"id" => {~"a;b", #{}}}})),
    ?assertError(invalid_response_header, Add(Response#{headers := #{~"connection" => ~"close"}})).

invalid_response_test() ->
    ?assertError(invalid_response, zev_http:response(99, #{}, <<>>)),
    ?assertError(body_not_allowed, zev_http:text(204, <<"body">>)),
    ?assertError(badarg, zev_http:text([9999])).
