-module(zev_error_handler_tests).
-include_lib("eunit/include/eunit.hrl").
-export([adding_handler/1, removing_handler/1, log/2]).

options_are_validated_at_compile_test() ->
    ?assertError({invalid_option, web, error_handler, expected_handler_or_false},
        zev_web:compile([], [], #{error_handler => bad})),
    ?assertError({invalid_option, web, error_handler, expected_handler_or_false},
        zev_web:compile([], [], #{error_handler => fun(_, _) -> unused end})),
    ?assertError({invalid_option, web, options, {unknown_keys, [other]}},
        zev_web:compile([], [], #{other => true})).

framework_errors_use_one_handler_test_() ->
    [?_test(begin
        Ref = make_ref(),
        Error = fun(#{error := Descriptor}) ->
            self() ! {Ref, Descriptor},
            zev_http:html(Status, ~"custom error")
        end,
        App = zev_web:compile(routes(), [], #{error_handler => Error}),
        Response = zev_web:handle(App, zev_web:request(Method, Path)),
        ?assertMatch(#{status := Status, body := ~"custom error"}, Response),
        ?assertEqual(false, maps:is_key('$zev_error', Response)),
        receive {Ref, Descriptor} ->
            ?assertEqual(Status, maps:get(status, Descriptor)),
            ?assertEqual(Reason, maps:get(reason, Descriptor)),
            case Status of
                500 -> ?assertEqual(maps:get(error_id, Descriptor),
                    maps:get(~"x-zev-error-id", maps:get(headers, Response)));
                _ -> ?assertEqual([reason, status], lists:sort(maps:keys(Descriptor)))
            end
        after 0 -> error(handler_not_called) end,
        receive {Ref, _} -> error(handler_called_twice) after 0 -> ok end
    end) || {Method, Path, Status, Reason} <- cases()].

fresh_context_contains_no_request_or_middleware_secrets_test() ->
    Ref = make_ref(),
    Middleware = fun(Ctx, Next) ->
        Next(Ctx#{state => #{secret => ~"private-state"}, session => ~"private-session",
            zev_session => ~"private-store", data => #{secret => ~"private-data"}})
    end,
    Error = fun(Ctx) ->
        self() ! {Ref, Ctx},
        zev_http:text(maps:get(status, maps:get(error, Ctx)), ~"safe")
    end,
    App = zev_web:compile([], [Middleware], #{error_handler => Error}),
    Request = zev_web:request(~"PRIVATE-METHOD", ~"/private-path", #{body => ~"private-body",
        headers => #{~"authorization" => ~"private-token"}, query_string => ~"private-query"}),
    ?assertMatch(#{status := 404}, zev_web:handle(App, Request)),
    receive {Ref, Ctx} ->
        ?assertEqual(#{request => zev_web:request(~"OTHER", ~"/"), params => #{}, state => #{},
            error => #{status => 404, reason => not_found}}, Ctx),
        ?assertEqual(nomatch, binary:match(term_to_binary(Ctx), ~"private-"))
    after 0 -> error(handler_not_called) end.

deliberate_errors_and_options_bypass_handler_test() ->
    Error = fun(_) -> error(error_handler_must_not_run) end,
    Direct = zev_http:json(404, #{error => missing_record}),
    Routes = [{get, ~"/direct", fun(_) -> Direct end} | routes()],
    App = zev_web:compile(Routes, [], #{error_handler => Error}),
    ?assertEqual(Direct#{headers => (maps:get(headers, Direct))#{
        ~"x-content-type-options" => ~"nosniff"}},
        zev_web:handle(App, zev_web:request(get, ~"/direct"))),
    ?assertMatch(#{status := 204, body := <<>>},
        zev_web:handle(App, zev_web:request(options, ~"/known"))),
    Changed = fun(Ctx, Next) -> (Next(Ctx))#{status => 418, body => ~"deliberate"} end,
    App2 = zev_web:compile([], [Changed], #{error_handler => Error}),
    ?assertMatch(#{status := 418, body := ~"deliberate"},
        zev_web:handle(App2, zev_web:request(get, ~"/missing"))).

default_response_retains_middleware_representation_test() ->
    Decorate = fun(Ctx, Next) ->
        zev_http:header(~"content-encoding", ~"gzip", (Next(Ctx))#{body => ~"compressed"})
    end,
    [begin
        App = zev_web:compile([], [Decorate], Options),
        Response = zev_web:handle(App, zev_web:request(get, ~"/missing")),
        ?assertMatch(#{status := 404, body := ~"compressed",
            headers := #{~"content-encoding" := ~"gzip"}}, Response),
        ?assertNot(maps:is_key('$zev_error', Response))
    end || Options <- [#{}, #{error_handler => false}, #{error_handler => fun(_) -> default end}]].

disabled_handler_preserves_external_middleware_unwinding_test() ->
    Ref = make_ref(),
    Outer = fun(Ctx, Next) ->
        Response = Next(Ctx),
        self() ! {Ref, normal_return},
        Response
    end,
    [begin
        Compiled = zev_web:compile([{get, ~"/", fun(_) -> error(secret_failure) end}], [], Options),
        App = zev_http:pipeline([Outer], Compiled),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, ~"/"))),
        receive {Ref, normal_return} -> error(exception_converted_inside_compiled_app) after 0 -> ok end
    end || Options <- [#{}, #{error_handler => false}]],
    Deliberate = zev_web:compile([{get, ~"/", fun(_) -> zev_http:text(500, ~"deliberate") end}]),
    ?assertMatch(#{body := ~"deliberate"}, zev_web:handle(zev_http:pipeline([Outer], Deliberate),
        zev_web:request(get, ~"/"))),
    receive {Ref, normal_return} -> ok after 0 -> error(missing_normal_return) end,
    Invalid = zev_web:compile([{get, ~"/", fun(_) -> invalid_response end}]),
    ?assertEqual(invalid_response, Invalid(#{request => zev_web:request(get, ~"/"),
        params => #{}, state => #{}})).

representation_headers_replaced_policy_and_cookies_preserved_test_() ->
    [?_test(begin
        Ref = make_ref(),
        Decorate = policy_middleware(Ref),
        Error = case Mode of
            success -> fun(_) -> zev_http:header(~"etag", ~"replacement",
                zev_http:html(405, ~"<h1>Unavailable</h1>")) end;
            failure -> fun(_) -> error(secret_error_renderer) end
        end,
        App = zev_web:compile(routes(), [Decorate], #{error_handler => Error}),
        Response = zev_web:handle(App, zev_web:request(post, ~"/known")),
        Headers = maps:get(headers, Response),
        ?assertEqual(~"GET, HEAD, OPTIONS", maps:get(~"allow", Headers)),
        ?assertEqual(~"no-store", maps:get(~"cache-control", Headers)),
        ?assertEqual(~"yes", maps:get(~"x-policy", Headers)),
        ?assertEqual(#{~"committed" => {~"once", #{}}}, maps:get(cookies, Response)),
        [ ?assertNot(maps:is_key(Name, Headers)) || Name <- stale_headers(), Name =/= ~"etag" ],
        case Mode of
            success ->
                ?assertEqual(~"replacement", maps:get(~"etag", Headers)),
                ?assertEqual(~"text/html; charset=utf-8", maps:get(~"content-type", Headers));
            failure ->
                ?assertEqual(~"Method Not Allowed", maps:get(body, Response)),
                ?assertEqual(~"text/plain; charset=utf-8", maps:get(~"content-type", Headers)),
                ?assertNot(maps:is_key(~"etag", Headers))
        end,
        receive {Ref, middleware_ran} -> ok after 0 -> error(middleware_not_called) end,
        receive {Ref, middleware_ran} -> error(middleware_replayed) after 0 -> ok end
    end) || Mode <- [success, failure]].

invalid_callback_results_fall_back_test_() ->
    BadResults = [unexpected, #{}, zev_http:text(500, ~"wrong status"),
        zev_http:cookie(~"new", ~"cookie", #{}, zev_http:text(404, ~"bad")),
        (zev_http:text(404, ~"bad"))#{zev_session => []},
        (zev_http:text(404, ~"bad"))#{stream => #{}},
        (zev_http:text(404, ~"bad"))#{other => secret},
        #{status => 404, headers => #{~"x-bad" => <<13, 10>>}, body => ~"bad"},
        #{status => 404, headers => #{}, body => [1024]}],
    [?_test(begin
        App = zev_web:compile([], [], #{error_handler => fun(_) -> Result end}),
        ?assertMatch(#{status := 404, body := ~"Not Found",
            headers := #{~"content-type" := ~"text/plain; charset=utf-8"}},
            zev_web:handle(App, zev_web:request(get, ~"/missing")))
    end) || Result <- BadResults].

failed_renderer_preserves_each_original_status_test_() ->
    [?_test(begin
        Ref = make_ref(),
        Error = fun(_) -> self() ! {Ref, called}, throw(secret_renderer_payload) end,
        App = zev_web:compile(routes(), [], #{error_handler => Error}),
        Response = zev_web:handle(App, zev_web:request(Method, Path)),
        ?assertEqual(Status, maps:get(status, Response)),
        ?assertEqual(generic(Status), maps:get(body, Response)),
        receive {Ref, called} -> ok after 0 -> error(missing_callback) end,
        receive {Ref, called} -> error(recursive_callback) after 0 -> ok end
    end) || {Method, Path, Status, _} <- cases()].

exception_and_renderer_diagnostics_are_sanitized_test() -> capture(fun(Ref) ->
    Error = fun(#{error := #{error_id := Id}}) ->
        self() ! {original_id, Id}, error({badmatch, ~"private-renderer-payload"})
    end,
    Decorate = fun(Ctx, Next) -> zev_http:header(~"x-zev-error-id", ~"overwritten", Next(Ctx)) end,
    Cors = zev_cors:middleware(#{origins => [~"https://allowed.test"]}),
    App = zev_web:compile(routes(), [Decorate, Cors], #{error_handler => Error}),
    Request = zev_web:request(get, ~"/crash", #{headers => #{~"origin" => ~"https://allowed.test"},
        body => ~"private-body", query_string => ~"private-query"}),
    Response = zev_web:handle(App, Request),
    Headers = maps:get(headers, Response),
    ?assertEqual(~"https://allowed.test", maps:get(~"access-control-allow-origin", Headers)),
    receive {original_id, Id} -> ?assertEqual(Id, maps:get(~"x-zev-error-id", Headers))
    after 0 -> error(missing_original_id) end,
    [Original, Renderer] = events(Ref, 2),
    #{msg := {report, First}} = Original,
    #{msg := {report, Second}} = Renderer,
    ?assertEqual(handler, maps:get(stage, First)),
    ?assertEqual(error_handler, maps:get(stage, Second)),
    ?assertEqual(maps:get(error_id, First), maps:get(~"x-zev-error-id", Headers)),
    ?assertEqual(nomatch, binary:match(term_to_binary([Original, Renderer, Response]), ~"private-"))
end).

cors_recovery_keeps_custom_presentation_test() ->
    Cors = zev_cors:middleware(#{origins => [~"https://allowed.test"]}),
    App = zev_web:compile(routes(), [Cors], #{error_handler => fun(_) ->
        zev_http:html(500, ~"<h1>Try again later</h1>") end}),
    Response = zev_web:handle(App, zev_web:request(get, ~"/crash", #{headers => #{
        ~"origin" => ~"https://allowed.test"}})),
    ?assertMatch(#{status := 500, body := ~"<h1>Try again later</h1>", headers := #{
        ~"access-control-allow-origin" := ~"https://allowed.test", ~"vary" := ~"Origin"}}, Response).

validation_and_unconsumed_session_effects_use_hook_test_() ->
    [?_test(begin
        Ref = make_ref(),
        App = zev_web:compile([{get, ~"/", Handler}], [], #{error_handler => fun(Ctx) ->
            self() ! {Ref, maps:get(error, Ctx)}, zev_http:text(500, ~"custom500") end}),
        ?assertMatch(#{status := 500, body := ~"custom500"},
            zev_web:handle(App, zev_web:request(get, ~"/"))),
        receive {Ref, #{status := 500, error_id := _}} -> ok after 0 -> error(missing_hook) end
    end) || Handler <- [fun(_) -> invalid_response end,
        fun(_) -> (zev_http:text(~"success"))#{zev_session => []} end]].

nested_requests_restore_metadata_and_call_each_handler_once_test() ->
    Previous = logger:get_process_metadata(),
    try
        logger:set_process_metadata(#{keep => marker}),
        Ref = make_ref(),
        Inner = zev_web:compile([], [], #{error_handler => fun(_) ->
            self() ! {Ref, inner}, zev_http:text(404, ~"inner") end}),
        Outer = zev_web:compile([{get, ~"/", fun(_) ->
            ?assertMatch(#{body := ~"inner"}, zev_web:handle(Inner, zev_web:request(get, ~"/missing"))),
            error(secret_outer)
        end}], [], #{error_handler => fun(_) ->
            self() ! {Ref, outer}, zev_http:text(500, ~"outer") end}),
        ?assertMatch(#{body := ~"outer"}, zev_web:handle(Outer, zev_web:request(get, ~"/"))),
        ?assertEqual(#{keep => marker}, logger:get_process_metadata()),
        receive {Ref, inner} -> ok after 0 -> error(missing_inner) end,
        receive {Ref, outer} -> ok after 0 -> error(missing_outer) end,
        receive {Ref, _} -> error(replayed_callback) after 0 -> ok end
    after
        case Previous of undefined -> logger:unset_process_metadata(); _ -> logger:set_process_metadata(Previous) end
    end.

raw_application_boundary_also_strips_marker_test() ->
    Response = zev_web:handle(fun(_) -> error(secret_raw) end, zev_web:request(get, ~"/")),
    ?assertMatch(#{status := 500}, Response),
    ?assertNot(maps:is_key('$zev_error', Response)).

routes() -> [{get, ~"/known", fun(_) -> zev_http:text(~"known") end},
    {get, ~"/crash", fun(_) -> error({badmatch, ~"private-exception-payload"}) end}].
cases() -> [{get, ~"/%xx", 400, bad_path}, {get, ~"/missing", 404, not_found},
    {post, ~"/known", 405, method_not_allowed}, {get, ~"/crash", 500, internal_error}].
generic(400) -> ~"Bad Request";
generic(404) -> ~"Not Found";
generic(405) -> ~"Method Not Allowed";
generic(500) -> ~"Internal Server Error".
stale_headers() -> [~"content-encoding", ~"content-range", ~"etag", ~"last-modified",
    ~"content-language", ~"content-location", ~"content-digest", ~"repr-digest", ~"digest", ~"content-md5"].
policy_middleware(Ref) -> fun(Ctx, Next) ->
    self() ! {Ref, middleware_ran},
    Response = lists:foldl(fun(Name, R) -> zev_http:header(Name, ~"stale", R) end,
        Next(Ctx), stale_headers()),
    zev_http:cookie(~"committed", ~"once", #{}, zev_http:header(~"cache-control", ~"no-store",
        zev_http:header(~"x-policy", ~"yes", Response)))
end.

adding_handler(Config) -> {ok, Config}.
removing_handler(_) -> ok.
log(#{msg := {report, #{event := zev_request_failed}}} = Event,
    #{config := #{owner := Pid, ref := Ref}}) -> Pid ! {Ref, Event}, ok;
log(_, _) -> ok.
capture(Fun) ->
    Ref = make_ref(),
    ok = logger:add_handler(zev_error_handler_capture, ?MODULE,
        #{level => error, config => #{owner => self(), ref => Ref}}),
    try Fun(Ref) after logger:remove_handler(zev_error_handler_capture) end.
events(_, 0) -> [];
events(Ref, N) -> receive {Ref, Event} -> [Event | events(Ref, N - 1)]
    after 1000 -> error(missing_diagnostic) end.
