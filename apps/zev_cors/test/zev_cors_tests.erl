-module(zev_cors_tests).
-include_lib("eunit/include/eunit.hrl").
-export([adding_handler/1, removing_handler/1, log/2]).

adding_handler(Config) -> {ok, Config}.
removing_handler(_) -> ok.
log(#{msg := {report, #{event := zev_request_completed} = Report}},
        #{config := #{owner := Owner}}) -> Owner ! {access, Report}, ok;
log(_, _) -> ok.

route_tracking_test() ->
    ok = logger:add_handler(zev_cors_access_test, ?MODULE, #{config => #{owner => self()}}),
    Previous = logger:get_process_metadata(),
    try
        lists:foreach(fun({Run, Status}) ->
            Ctx = ctx(<<"GET">>, #{<<"origin">> => <<"https://spa.test">>}),
            Pipeline = zev_http:pipeline([zev_request_log:middleware(), middleware()],
                fun(_) -> zev_diagnostics:route(#{path => <<"/users/:id">>}, Run) end),
            Response = zev_diagnostics:boundary(maps:get(request, Ctx), fun() -> Pipeline(Ctx) end),
            ?assertMatch(#{status := Status, headers := #{
                <<"access-control-allow-origin">> := <<"https://spa.test">>}}, Response),
            receive {access, Report} ->
                ?assertMatch(#{route := <<"/users/:id">>, status := Status}, Report)
            after 1000 -> error(missing_access_log) end,
            ?assertEqual(Previous, logger:get_process_metadata())
        end, [
            {fun() -> zev_http:text(<<"ok">>) end, 200},
            {fun() -> error(test_failure) end, 500},
            {fun() ->
                zev_diagnostics:boundary(#{method => <<"GET">>}, fun() ->
                    zev_diagnostics:route(#{path => <<"/inner">>}, fun() -> error(inner_failure) end)
                end),
                zev_http:text(<<"outer">>)
            end, 200}
        ])
    after logger:remove_handler(zev_cors_access_test) end.

middleware() -> zev_cors:middleware(#{origins => [<<"https://spa.test">>], credentials => true}).
ctx(Method, Headers) -> #{request => #{method => Method, headers => Headers}, state => #{}}.

preflight_test() ->
    M = middleware(),
    Request = #{<<"origin">> => <<"https://spa.test">>, <<"access-control-request-method">> => <<"POST">>,
        <<"access-control-request-headers">> => <<"Content-Type, X-CSRF-Token">>},
    Never = fun(_) -> error(preflight_must_not_enter_session_middleware) end,
    ?assertMatch(#{status := 204, headers := #{<<"access-control-allow-origin">> := <<"https://spa.test">>,
        <<"access-control-allow-credentials">> := <<"true">>}}, M(ctx(<<"OPTIONS">>, Request), Never)),
    ?assertMatch(#{status := 403}, M(ctx(<<"OPTIONS">>, Request#{<<"access-control-request-method">> => <<"DELETE">>}), Never)),
    ?assertMatch(#{status := 403}, M(ctx(<<"OPTIONS">>, Request#{<<"access-control-request-headers">> => <<"authorization">>}), Never)),
    Bad = M(ctx(<<"OPTIONS">>, Request#{<<"origin">> => <<"https://evil.test">>}), Never),
    ?assertNot(maps:is_key(<<"access-control-allow-origin">>, maps:get(headers, Bad))).

%% Cowboy passes header bytes through unchanged, so a client can ask for header
%% names that are not UTF-8. Refuse them like any other name that is not allowed.
preflight_requested_header_bytes_test() ->
    M = middleware(),
    Never = fun(_) -> error(preflight_must_not_enter_session_middleware) end,
    Preflight = fun(Requested) ->
        M(ctx(<<"OPTIONS">>, #{<<"origin">> => <<"https://spa.test">>,
            <<"access-control-request-method">> => <<"POST">>,
            <<"access-control-request-headers">> => Requested}), Never)
    end,
    ?assertMatch(#{status := 204}, Preflight(<<" Content-Type\t,\tX-CSRF-TOKEN ">>)),
    Unknown = Preflight(<<"x-unknown">>),
    ?assertMatch(#{status := 403, headers := #{<<"access-control-allow-origin">> := <<"https://spa.test">>}}, Unknown),
    lists:foreach(fun(Requested) ->
        ?assertEqual({Requested, Unknown}, {Requested, Preflight(Requested)})
    end, [<<"x-", 255>>, <<255>>, <<255, "content-type">>, <<"content-type", 255>>,
          <<"content-type, ", 255>>, <<"content-type,", 255, ",x-csrf-token">>,
          %% An overlong encoding, a UTF-16 surrogate, and a cut-off sequence.
          <<192, 128>>, <<237, 160, 128>>, <<"x-", 226, 130>>,
          %% Only spaces and tabs are trimmed; other whitespace stays in the value.
          <<"\vcontent-type">>, <<"content-type", 194, 160>>]),
    lists:foreach(fun(Byte) ->
        Status = case Byte =:= $\s orelse Byte =:= $\t of true -> 204; false -> 403 end,
        ?assertMatch({Byte, #{status := Status}}, {Byte, Preflight(<<Byte, "content-type">>)})
    end, lists:seq(0, 255)).

errors_and_vary_test() ->
    M = middleware(), Ctx = ctx(<<"POST">>, #{<<"origin">> => <<"https://spa.test">>}),
    R = M(Ctx, fun(_) -> zev_http:header(<<"vary">>, <<"Accept">>, zev_http:json(403, #{error => csrf_rejected})) end),
    ?assertMatch(#{status := 403, headers := #{<<"vary">> := <<"Accept, Origin">>,
        <<"access-control-allow-origin">> := <<"https://spa.test">>}}, R),
    Broken = M(Ctx, fun(_) -> error(broken) end),
    ?assertMatch(#{status := 500, headers := #{<<"access-control-allow-origin">> := <<"https://spa.test">>}}, Broken),
    Plain = M(ctx(<<"GET">>, #{}), fun(_) -> zev_http:text(<<>>)
    end),
    ?assertEqual(<<"Origin">>, maps:get(<<"vary">>, maps:get(headers, Plain))),
    ?assertNot(maps:is_key(<<"access-control-allow-origin">>, maps:get(headers, Plain))).

early_error_headers_test() ->
    Headers = zev_cors:early_error_headers(#{origins => [<<"https://spa.test">>], credentials => true}),
    Allowed = Headers(#{<<"origin">> => <<"https://spa.test">>}),
    ?assertEqual(<<"Origin">>, maps:get(<<"vary">>, Allowed)),
    ?assertEqual(<<"https://spa.test">>, maps:get(<<"access-control-allow-origin">>, Allowed)),
    ?assertEqual(<<"true">>, maps:get(<<"access-control-allow-credentials">>, Allowed)),
    lists:foreach(fun(Origin) ->
        Denied = Headers(#{<<"origin">> => Origin}),
        ?assertEqual(#{<<"vary">> => <<"Origin">>}, Denied)
    end, [<<"https://evil.test">>, <<"null">>, <<"https://spa.test/">>,
          <<"https://spa.test, https://evil.test">>]),
    ?assertEqual(#{<<"vary">> => <<"Origin">>}, Headers(#{})),
    Public = zev_cors:early_error_headers(#{origins => [<<"https://spa.test">>]}),
    PublicAllowed = Public(#{<<"origin">> => <<"https://spa.test">>}),
    ?assertNot(maps:is_key(<<"access-control-allow-credentials">>, PublicAllowed)).

%% A browser never sends a scheme's default port, so an allowlist entry that
%% writes it must match the origin without it. Any other port stays exact.
default_port_origin_test() ->
    Options = #{origins => [~"https://spa.test:443", ~"http://localhost:80", ~"https://admin.test:8443"]},
    M = zev_cors:middleware(Options),
    Early = zev_cors:early_error_headers(Options),
    Allow = fun(Origin) ->
        Preflight = M(ctx(~"OPTIONS", #{~"origin" => Origin,
            ~"access-control-request-method" => ~"POST"}), fun(_) -> error(not_called) end),
        Ordinary = M(ctx(~"GET", #{~"origin" => Origin}), fun(_) -> zev_http:text(<<>>) end),
        {maps:get(status, Preflight),
         [maps:get(~"access-control-allow-origin", Headers, none) || Headers <-
            [maps:get(headers, Preflight), maps:get(headers, Ordinary), Early(#{~"origin" => Origin})]]}
    end,
    [?assertEqual({204, [Origin, Origin, Origin]}, Allow(Origin)) ||
        Origin <- [~"https://spa.test", ~"http://localhost", ~"https://admin.test:8443"]],
    [?assertEqual({Origin, {403, [none, none, none]}}, {Origin, Allow(Origin)}) ||
        Origin <- [~"https://spa.test:443", ~"http://localhost:80", ~"https://admin.test",
            ~"https://spa.test:8443", ~"http://spa.test"]].

invalid_config_test() ->
    ?assertError({invalid_option, cors, options, {unknown_keys, [alpha, zeta]}},
        zev_cors:middleware(#{origins => [<<"https://spa.test">>],
            zeta => <<"secret-value">>, alpha => true})),
    [?assertError({invalid_option, cors, origins, expected_nonempty_origin_list}, zev_cors:middleware(#{origins => [Origin]})) ||
        Origin <- [<<"*">>, <<"null">>, <<"https://spa.test/">>, <<"https://spa.test\n">>]],
    ?assertError({invalid_option, cors, headers, expected_header_list}, zev_cors:middleware(#{origins => [<<"https://spa.test">>], headers => [<<"*">>]})).

optional_headers_test() ->
    Origin = ~"https://spa.test",
    Policy = #{origins => [Origin], max_age => 0, expose_headers => [~"etag", ~"x-page"]},
    Run = fun(M, Method, Headers) ->
        #{headers := H} = M(ctx(Method, Headers), fun(_) -> zev_http:text(~"ok") end),
        maps:with([~"access-control-max-age", ~"access-control-expose-headers"], H)
    end,
    M = zev_cors:middleware(Policy),
    H = #{~"origin" => Origin},
    Pre = H#{~"access-control-request-method" => ~"POST"},
    ?assertEqual(#{~"access-control-max-age" => ~"0"}, Run(M, ~"OPTIONS", Pre)),
    ?assertEqual(#{~"access-control-expose-headers" => ~"etag, x-page"}, Run(M, ~"GET", H)),
    ?assertEqual(#{}, Run(M, ~"GET", #{~"origin" => ~"https://other.test"})),
    ?assertEqual(#{}, Run(M, ~"OPTIONS", Pre#{~"access-control-request-method" => ~"DELETE"})),
    ?assertEqual(#{}, Run(middleware(), ~"OPTIONS", Pre)),
    ?assertEqual(#{}, Run(middleware(), ~"GET", H)),
    lists:foreach(fun({Key, Value}) ->
        ?assertError({invalid_option, cors, Key, _}, zev_cors:early_error_headers(Policy#{Key => Value})),
        ?assertError({invalid_option, cors, Key, _}, zev_cors:middleware(Policy#{Key => Value}))
    end, [{max_age, -1}, {max_age, 0.5}, {expose_headers, [~"*"]}, {expose_headers, [~"x\n"]}]).
