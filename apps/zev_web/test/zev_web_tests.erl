-module(zev_web_tests).
-include_lib("eunit/include/eunit.hrl").

socket_free_app_test() ->
    App = zev_web:compile([{get, <<"/hello/:name">>, fun(Req) ->
        zev_http:text(zev_http:param(<<"name">>, Req))
    end}]),
    ?assertMatch(#{status := 200, body := <<"Ada">>},
        zev_web:handle(App, zev_web:request(get, <<"/hello/Ada">>))),
    ?assertMatch(#{status := 404}, zev_web:handle(App, zev_web:request(get, <<"/missing">>))),
    ?assertMatch(#{status := 400}, zev_web:handle(App, zev_web:request(get, <<"/%xx">>))).

method_responses_test() ->
    App = zev_web:compile([{get, <<"/">>, fun(_) -> zev_http:text(<<"ok">>) end}]),
    ?assertMatch(#{status := 405, headers := #{<<"allow">> := <<"GET, HEAD, OPTIONS">>}},
        zev_web:handle(App, zev_web:request(post, <<"/">>))),
    ?assertMatch(#{status := 204, body := <<>>},
        zev_web:handle(App, zev_web:request(options, <<"/">>))),
    ?assertMatch(#{status := 404},
        zev_web:handle(App, zev_web:request(options, <<"/missing">>))).

route_inventory_test() ->
    Handler = fun(_) -> error(handler_must_not_run) end,
    Middleware = fun(_, _) -> error(middleware_must_not_run) end,
    Routes = [{post, <<"/users/:name">>, [Middleware], Handler},
        {<<"GET">>, <<"/users/:id">>, Handler}, {head, <<"/">>, Handler}],
    ?assertEqual([#{method => <<"HEAD">>, path => <<"/">>},
        #{method => <<"GET">>, path => <<"/users/:id">>},
        #{method => <<"POST">>, path => <<"/users/:name">>}], zev_web:routes(Routes)),
    ?assertEqual([], zev_web:routes([])),
    ?assertError({duplicate_route, <<"GET">>}, zev_web:routes([
        {get, <<"/:id">>, Handler}, {get, <<"/:name">>, Handler}])),
    ?assertError({invalid_route_path, <<"/%61">>},
        zev_web:routes([{get, <<"/%61">>, Handler}])).

global_and_route_middleware_test() ->
    Global = fun(Req, Next) ->
        zev_http:header(<<"x-global">>, <<"yes">>, Next(zev_http:assign(global, true, Req)))
    end,
    Route = fun(#{params := #{<<"id">> := Id}, state := #{global := true}} = Req, Next) ->
        Next(zev_http:assign(id, Id, Req))
    end,
    Handler = fun(#{state := #{id := Id}}) -> zev_http:text(Id) end,
    App = zev_web:compile([{get, <<"/:id">>, [Route], Handler}], [Global]),
    ?assertMatch(#{body := <<"42">>, headers := #{<<"x-global">> := <<"yes">>}},
        zev_web:handle(App, zev_web:request(get, <<"/42">>))),
    ?assertMatch(#{status := 404, headers := #{<<"x-global">> := <<"yes">>}},
        zev_web:handle(App, zev_web:request(get, <<"/missing/route">>))).

route_groups_preserve_nested_order_and_matched_context_test() ->
    Trace = fun(Name) -> fun(#{params := #{~"id" := ~"42"},
        route := #{method := ~"GET", path := ~"/members/:id"}} = Ctx, Next) ->
        Steps = maps:get(steps, maps:get(state, Ctx), []),
        Response = Next(zev_http:assign(steps, Steps ++ [Name], Ctx)),
        zev_http:header(Name, ~"visited", Response)
    end end,
    Outer = Trace(~"outer"), Inner = Trace(~"inner"), Route = Trace(~"route"),
    Handler = fun(#{state := #{steps := Steps}}) -> zev_http:text(lists:join(~",", Steps)) end,
    Group = zev_web:group([Outer], zev_web:group([Inner],
        [{get, ~"/members/:id", [Route], Handler}])),
    ?assertEqual([{get, ~"/members/:id", [Outer, Inner, Route], Handler}], Group),
    Public = {get, ~"/public", fun(_) -> zev_http:text(~"public") end},
    App = zev_web:compile([Public | Group]),
    Response = zev_web:handle(App, zev_web:request(get, ~"/members/42")),
    ?assertEqual(~"outer,inner,route", iolist_to_binary(maps:get(body, Response))),
    ?assertMatch(#{headers := #{~"outer" := ~"visited", ~"inner" := ~"visited",
        ~"route" := ~"visited"}}, Response),
    ?assertMatch(#{body := ~"public"}, zev_web:handle(App, zev_web:request(get, ~"/public"))).

route_groups_preserve_short_circuit_and_method_responses_test() ->
    Deny = fun(_, _) -> zev_http:text(403, ~"denied") end,
    Never = fun(_, _) -> error(inner_middleware_must_not_run) end,
    Handler = fun(_) -> error(handler_must_not_run) end,
    App = zev_web:compile(zev_web:group([Deny], [{get, ~"/private", [Never], Handler}])),
    ?assertMatch(#{status := 403, body := ~"denied"},
        zev_web:handle(App, zev_web:request(get, ~"/private"))),
    ?assertMatch(#{status := 403}, zev_web:handle(App, zev_web:request(head, ~"/private"))),
    ?assertMatch(#{status := 404}, zev_web:handle(App, zev_web:request(get, ~"/missing"))),
    ?assertMatch(#{status := 405, headers := #{~"allow" := ~"GET, HEAD, OPTIONS"}},
        zev_web:handle(App, zev_web:request(post, ~"/private"))),
    ?assertMatch(#{status := 204}, zev_web:handle(App, zev_web:request(options, ~"/private"))),
    Explicit = zev_web:compile(zev_web:group([], [
        {get, ~"/explicit", fun(_) -> zev_http:text(~"get") end},
        {head, ~"/explicit", fun(_) -> zev_http:text(~"head") end},
        {options, ~"/explicit", fun(_) -> zev_http:text(~"options") end}])),
    ?assertMatch(#{body := ~"head"}, zev_web:handle(Explicit, zev_web:request(head, ~"/explicit"))),
    ?assertMatch(#{body := ~"options"}, zev_web:handle(Explicit, zev_web:request(options, ~"/explicit"))).

route_groups_keep_validation_and_do_not_execute_code_test() ->
    Handler = fun(_) -> error(handler_must_not_run) end,
    Middleware = fun(_, _) -> error(middleware_must_not_run) end,
    Group = zev_web:group([Middleware], [{get, ~"/members/:id", Handler}]),
    ?assertEqual([#{method => ~"GET", path => ~"/members/:id"}], zev_web:routes(Group)),
    ?assertError({duplicate_route, ~"GET"}, zev_web:compile(
        Group ++ zev_web:group([], [{get, ~"/members/:name", Handler}]))),
    ?assertError({invalid_route_path, ~"/%61"}, zev_web:compile(
        zev_web:group([], [{get, ~"/%61", Handler}]))),
    ?assertError(function_clause, zev_web:group(Middleware, [])),
    ?assertError(function_clause, zev_web:group([], not_a_list)),
    ?assertError(function_clause, zev_web:group([], [{get, ~"/", not_a_list, Handler}])),
    ?assertEqual([], zev_web:group([Middleware], [])).

error_boundary_test_() ->
    [?_assertMatch(#{status := 500, body := <<"Internal Server Error">>,
        headers := #{<<"x-content-type-options">> := <<"nosniff">>}},
        zev_web:handle(zev_web:compile([{get, <<"/">>, Handler}]), zev_web:request(get, <<"/">>))) ||
        Handler <- [fun(_) -> error(secret) end, fun(_) -> throw(secret) end,
            fun(_) -> exit(secret) end,
            fun(_) -> #{status => 200, body => <<>>, headers => #{<<"x">> => <<"\r\n">>}} end]].

api_errors_test() ->
    App = zev_web:compile([{get, ~"/", fun(_) -> error(private) end}],
        [], #{error_handler => fun zev_api:framework_error/1}),
    #{status := 500, headers := #{~"x-zev-error-id" := Id}, body := Body} =
        zev_web:handle(App, zev_web:request(get, ~"/")),
    ?assertEqual(#{~"error" => ~"internal_error", ~"error_id" => Id},
        json:decode(iolist_to_binary(Body))),
    #{status := 405, headers := #{~"allow" := ~"GET, HEAD, OPTIONS"}, body := Denied} =
        zev_web:handle(App, zev_web:request(post, ~"/")),
    ?assertEqual(#{~"error" => ~"method_not_allowed"}, json:decode(iolist_to_binary(Denied))).
