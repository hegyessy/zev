-module(zev_http_tests).
-include_lib("eunit/include/eunit.hrl").

websocket_response_test() ->
    Upgrade = #{status => 101, headers => #{}, body => <<>>, websocket => {?MODULE, []}},
    ?assertEqual(Upgrade, zev_http:validate(Upgrade)),
    lists:foreach(fun(R) -> ?assertError(invalid_response, zev_http:validate(R)) end,
        [maps:remove(websocket, Upgrade), Upgrade#{status := 200},
         Upgrade#{body := ~"invalid"}, Upgrade#{stream => #{}},
         Upgrade#{websocket := {42, []}}]).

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
            {<<"name=Ada&">>, {ok, #{<<"name">> => <<"Ada">>}}},
            {<<"&name=Ada&&team=R%26D">>, {ok, #{<<"name">> => <<"Ada">>, <<"team">> => <<"R&D">>}}},
            {<<"name=Ada&&flag">>, {error, 400}},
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

%% Cowboy passes header bytes through unchanged, so a client can send a
%% content type that is not UTF-8. That is the client's error: 415, no exception.
form_media_type_test_() ->
    Form = <<"application/x-www-form-urlencoded">>,
    Fields = {ok, #{<<"name">> => <<"ada">>}},
    [?_assertEqual(Expected, form_with(ContentType)) ||
        {ContentType, Expected} <- [
            {<<" \tApplication/X-WWW-Form-URLEncoded\t ; charset=utf-8">>, Fields},
            {<<Form/binary, ";charset=", 255>>, Fields},
            {<<"text/plain">>, {error, 415}},
            {<<255, Form/binary>>, {error, 415}},
            {<<Form/binary, 255>>, {error, 415}},
            {<<"application/x-www-form-", 255, "urlencoded">>, {error, 415}},
            {<<255>>, {error, 415}},
            %% An overlong encoding, a UTF-16 surrogate, and a cut-off sequence.
            {<<192, 128, Form/binary>>, {error, 415}},
            {<<237, 160, 128, Form/binary>>, {error, 415}},
            {<<Form/binary, 226, 130>>, {error, 415}},
            %% Only spaces and tabs are trimmed; other whitespace stays in the value.
            {<<"\v", Form/binary>>, {error, 415}},
            {<<Form/binary, 194, 160>>, {error, 415}}
        ]].

form_media_type_any_byte_test() ->
    Form = <<"application/x-www-form-urlencoded">>,
    lists:foreach(fun(Byte) ->
        Expected = case Byte =:= $\s orelse Byte =:= $\t of
            true -> {ok, #{<<"name">> => <<"ada">>}};
            false -> {error, 415}
        end,
        ?assertEqual({Byte, Expected}, {Byte, form_with(<<Byte, Form/binary>>)})
    end, lists:seq(0, 255)).

form_with(ContentType) ->
    zev_http:form(#{request => #{body => <<"name=ada">>,
        headers => #{<<"content-type">> => ContentType}}}).

redirect_test() ->
    ?assertMatch(#{status := 303, headers := #{<<"location">> := <<"/members/1">>}, body := <<>>},
        zev_http:redirect(<<"/members/1">>)),
    ?assertError(invalid_response_header, zev_http:redirect(<<"/\r\nx: injected">>)).

cookie_validation_test() ->
    Response = zev_http:text(<<"ok">>),
    ?assertMatch(#{cookies := #{<<"csrf">> := {<<"token">>, #{http_only := true}}}},
        zev_http:cookie(<<"csrf">>, <<"token">>, #{http_only => true}, Response)),
    ?assertError(invalid_cookie, zev_http:cookie(<<"csrf">>, <<"value; injected">>, #{}, Response)),
    ?assertError({invalid_option, cookie, path, invalid_path},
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

configurable_form_limits_test() ->
    Ctx = fun(Body) -> #{request => #{body => Body,
        headers => #{~"content-type" => ~"application/x-www-form-urlencoded"}}} end,
    Short = Ctx(~"a=b"),
    ?assertEqual({ok, #{~"a" => ~"b"}}, zev_http:form(Short, #{max_fields => 1, max_bytes => 3})),
    ?assertEqual({error, 413}, zev_http:form(Short, #{max_bytes => 2})),
    ?assertEqual({error, 400}, zev_http:form(Ctx(~"a=b&"), #{max_fields => 1})),
    ?assertEqual({error, 400}, zev_http:form(Ctx(~"a=b&a=c"), #{max_fields => 2})),
    ?assertEqual({ok, #{}}, zev_http:form(Ctx(<<>>), #{max_fields => 0, max_bytes => 0})),
    Data = binary:copy(~"x", 65535),
    Large = Ctx(<<"a=", Data/binary>>),
    ?assertEqual({error, 413}, zev_http:form(Large)),
    ?assertEqual({ok, #{~"a" => Data}}, zev_http:form(Large, #{max_bytes => 65537})),
    ?assertError({invalid_option, form, max_fields, expected_nonnegative_integer},
        zev_http:form(Short, #{max_fields => -1})),
    ?assertError({invalid_option, form, options, {unknown_keys, [duplicates]}},
        zev_http:form(Short, #{duplicates => list})).

option_fields_test() ->
    ?assertError({invalid_option, json_body, max_bytes, expected_nonnegative_integer},
        zev_http:json_body(#{}, #{max_bytes => secret})),
    ?assertError({invalid_option, cookie, same_site, invalid_value},
        zev_http:cookie(~"name", ~"v", #{same_site => secret}, zev_http:text(<<>>))),
    ?assertError({invalid_option, cookie, options, expected_map},
        zev_http:cookie(~"name", ~"v", [], zev_http:text(<<>>))),
    ?assertError({invalid_option, sse, authorize, {expected_function, 0}},
        zev_sse:response([topic], fun() -> close end, #{authorize => secret})).

form_list_fields_test() ->
    ?assertError({invalid_option, form, list_fields, _},
        zev_http:form_parser(#{list_fields => [tags]})),
    Parse = zev_http:form_parser(#{list_fields => [~"tags", ~"empty"]}),
    Form = fun(Body) -> Parse(#{request => #{body => Body,
        headers => #{~"content-type" => ~"application/x-www-form-urlencoded"}}}) end,
    ?assertEqual({ok, #{~"tags" => [~"x"]}}, Form(~"tags=x")),
    ?assertEqual({ok, #{~"tags" => [~"a", ~"b"], ~"x" => ~"1"}}, Form(~"tags=a&x=1&ta%67s=b")),
    ?assertEqual({error, 400}, Form(~"x=1&x=2")),
    ?assertEqual({error, 400}, Form(~"tags")).
