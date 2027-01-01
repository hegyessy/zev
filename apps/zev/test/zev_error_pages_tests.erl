-module(zev_error_pages_tests).
-include_lib("eunit/include/eunit.hrl").

configuration_and_text_defaults_test() ->
    ?assertEqual(false, maps:get(error_handler, zev:config(zev_error_page_app))),
    [ ?assertError({invalid_option, config, error_handler, expected_handler_or_false},
        zev:config(zev_error_page_app, #{error_handler => Value})) ||
        Value <- [true, error_page, fun(_, _) -> ok end] ],
    App = compile(#{}),
    ?assertMatch(#{status := 404, body := ~"Not Found"}, request(App, get, ~"/absent")),
    ?assertMatch(#{status := 500, body := ~"Internal Server Error"}, request(App, get, ~"/crash")).

error_templates_test() ->
    App = compile(#{error_handler => #{404 => ~"error"}}),
    [begin
        Missing = request(App, Method, ~"/absent"),
        ?assertMatch(#{status := 404}, Missing),
        ?assertEqual(~"<main>error 404 </main>", body(Missing))
    end || Method <- [get, head]],
    ?assertMatch(#{status := 405, headers := #{~"allow" := ~"GET, HEAD, OPTIONS"},
        body := ~"Method Not Allowed"}, request(App, post, ~"/")),
    ?assertMatch(#{status := 400, body := ~"Bad Request"}, request(App, get, ~"/bad/%")),
    ?assertMatch(#{status := 500, headers := #{~"x-zev-error-id" := _},
        body := ~"Internal Server Error"}, request(App, get, ~"/crash")),
    ?assertMatch(#{status := 404, headers := #{~"content-type" := ~"application/json"}},
        request(App, get, ~"/json")),
    ?assertError({unknown_template, ~"missing"}, compile(#{error_handler => #{404 => ~"missing"}})),
    ?assertError({unknown_template, ~"missing"}, compile(#{views => #{layout => ~"missing"}})).

invalid_error_templates_test() ->
    [?assertError({invalid_option, config, error_handler, expected_error_templates},
        zev:config(zev_error_page_app, #{error_handler => Templates})) ||
        Templates <- [#{}, #{secret => ~"hidden"}, #{200 => ~"home"}, #{404 => false}, #{404 => <<>>}]],
    ?assertError({invalid_option, config, error_handler, templates_require_views},
        zev:config(zev_error_page_app, #{views => false, error_handler => #{404 => ~"error"}})).

ordinary_error_pages_use_the_normal_layout_test() ->
    App = compile(#{error_handler => error_page()}),
    ?assertEqual(~"<main>normal</main>", body(request(App, get, ~"/"))),
    ?assertEqual(~"<main>error 404 </main>", body(request(App, get, ~"/absent"))),
    ?assertEqual(~"<main>error 400 </main>", body(request(App, get, ~"/bad/%"))),
    ServerError = request(App, get, ~"/crash"),
    #{status := 500, headers := Headers} = ServerError,
    Id = maps:get(~"x-zev-error-id", Headers),
    ?assertEqual(iolist_to_binary([~"<main>error 500 ", Id, ~"</main>"]), body(ServerError)),
    ?assertEqual(~"text/html; charset=utf-8", maps:get(~"content-type", Headers)),
    ?assertEqual(~"nosniff", maps:get(~"x-content-type-options", Headers)),
    MethodError = request(App, post, ~"/"),
    ?assertMatch(#{status := 405, headers := #{~"allow" := ~"GET, HEAD, OPTIONS"}}, MethodError),
    ?assertEqual(~"<main>error 405 </main>", body(MethodError)),
    ?assertEqual(~"<main>error 404 </main>", body(request(App, head, ~"/absent"))).

binary_layouts_wrap_normal_and_error_pages_test() ->
    App = compile(#{views => #{layout => ~"layouts/site"}, error_handler => error_page()}),
    ?assertEqual(~"<section>normal</section>", body(request(App, get, ~"/"))),
    ?assertEqual(~"<section>error 404 </section>", body(request(App, get, ~"/absent"))),
    Failure = request(App, get, ~"/crash"),
    Id = maps:get(~"x-zev-error-id", maps:get(headers, Failure)),
    ?assertEqual(iolist_to_binary([~"<section>error 500 ", Id, ~"</section>"]), body(Failure)).

views_can_be_disabled_for_text_error_handlers_test() ->
    Handler = fun(#{error := #{status := Status}} = Ctx) ->
        ?assertNot(maps:is_key(view, Ctx)),
        ?assert(maps:is_key(assets, Ctx)),
        zev_http:text(Status, ~"custom text")
    end,
    App = zev:compile(zev_error_page_app, #{port => 0, request_log => false,
        static => false, views => false, error_handler => Handler}),
    ?assertMatch(#{status := 404, body := ~"custom text"}, request(App, get, ~"/absent")).

deliberate_error_responses_are_not_rendered_test() ->
    Handler = fun(_) -> error(unexpected_error_handler) end,
    App = compile(#{error_handler => Handler}),
    ?assertEqual(~"deliberate", body(request(App, get, ~"/text"))),
    ?assertMatch(#{status := 404, headers := #{~"content-type" := ~"application/json"}},
        request(App, get, ~"/json")),
    ?assertEqual(#{~"error" => ~"deliberate"}, json:decode(body(request(App, get, ~"/json")))).

error_context_is_fresh_and_application_middleware_runs_once_test() ->
    Self = self(),
    Secret = ~"request-secret-value",
    Middleware = fun(Ctx, Next) ->
        Self ! application_middleware,
        Next(Ctx#{state => #{secret => Secret}, store => {database, Self},
            data => #{secret => Secret}, authentication => #{secret => Secret}})
    end,
    Handler = fun(Ctx) -> Self ! {error_context, Ctx}, (error_page())(Ctx) end,
    App = compile(#{middleware => [Middleware], error_handler => Handler}),
    Response = zev_web:handle(App, zev_web:request(get, ~"/crash", #{body => Secret,
        query_string => Secret, headers => #{~"authorization" => Secret, ~"cookie" => Secret}})),
    ?assertEqual(500, maps:get(status, Response)),
    receive application_middleware -> ok after 0 -> error(middleware_missing) end,
    receive application_middleware -> error(middleware_repeated) after 0 -> ok end,
    Ctx = receive {error_context, ErrorCtx} -> ErrorCtx after 0 -> error(context_missing) end,
    ?assertEqual([assets, error, params, request, state, view], lists:sort(maps:keys(Ctx))),
    ?assertEqual(#{}, maps:get(params, Ctx)),
    ?assertEqual(#{}, maps:get(state, Ctx)),
    ?assertEqual(zev_web:request(get, ~"/"), maps:get(request, Ctx)),
    ?assertEqual(nomatch, binary:match(term_to_binary(Ctx), Secret)),
    ?assertEqual(nomatch, binary:match(body(Response), ~"private exception payload")).

failed_error_pages_fall_back_once_with_the_original_error_id_test() ->
    [begin
        Self = self(),
        Handler = fun(#{error := Error} = Ctx) ->
            Self ! {render_attempt, Error}, (error_page())(Ctx)
        end,
        App = compile(maps:merge(Options, #{error_handler => Handler})),
        Response = request(App, get, ~"/crash"),
        ?assertMatch(#{status := 500, body := ~"Internal Server Error"}, Response),
        #{error_id := Id} = receive {render_attempt, Error} -> Error
            after 0 -> error(no_error_render) end,
        ?assertEqual(Id, maps:get(~"x-zev-error-id", maps:get(headers, Response))),
        receive {render_attempt, _} -> error(recursive_error_render) after 0 -> ok end
    end || Options <- [#{views => #{layout => zev_error_page_broken_layout}},
        #{views => #{engines => #{mustache => {zev_mustache, #{templates => #{}}}}}}] ].

failed_page_session_effects_are_not_committed_or_retried_test() ->
    {ok, _} = application:ensure_all_started(zev_session),
    {ok, Store} = zev_session_memory:start_link(#{}),
    try
        Settings = #{sessions => #{origin => ~"https://app.test",
            store => {zev_error_page_store, {Store, self()}}}, error_handler => error_page()},
        Client0 = zev_test:new(compile(Settings), ~"https://app.test"),
        {First, Anonymous} = zev_test:get(Client0, ~"/session"),
        ?assertEqual(unchanged, binary_to_term(body(First), [safe])),
        ?assertEqual([], store_operations()),
        {Started, Client} = zev_test:get(Anonymous, ~"/session-start"),
        ?assertEqual(~"ready", body(Started)),
        ?assertEqual([create], store_operations()),
        {Failed, _} = zev_test:get(Client, ~"/session-crash"),
        ?assertEqual(500, maps:get(status, Failed)),
        ?assertEqual([load], store_operations()),
        ?assertNot(maps:is_key(cookies, Failed)),
        {Read, _} = zev_test:get(Client, ~"/session"),
        ?assertEqual(unchanged, binary_to_term(body(Read), [safe])),
        ?assertEqual([load, touch], store_operations())
    after gen_server:stop(Store) end.

error_renderer_cannot_acknowledge_new_session_effects_test() ->
    Handler = fun(#{error := #{status := Status}}) ->
        zev_session:put(value, changed, zev_http:text(Status, ~"false success"))
    end,
    App = compile(#{error_handler => Handler}),
    ?assertMatch(#{status := 404, body := ~"Not Found"}, request(App, get, ~"/absent")),
    ?assertMatch(#{status := 500, body := ~"Internal Server Error"}, request(App, get, ~"/crash")).

error_resources_reload_atomically_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-error-pages-" ++ integer_to_list(erlang:unique_integer([positive]))),
    File = filename:join(Root, "error.txt"),
    ok = filelib:ensure_dir(File),
    ok = file:write_file(File, ~"before"),
    {ok, _} = zev:start(zev_error_page_app, #{port => 0, static => false, request_log => false,
        error_handler => error_page(), views => #{directory => Root, engine => custom,
            layout => zev_error_page_layout, engines => #{custom => {zev_error_page_renderer,
                #{observer => self()}}}}}),
    try
        ?assertEqual(1, prepare_count()),
        {Initial, Old} = snapshot(),
        ?assertEqual(~"<main>normal</main>", body(request(Old, get, ~"/"))),
        ?assertEqual(~"<main>before</main>", body(request(Old, get, ~"/absent"))),
        ok = file:write_file(File, ~"after"),
        ok = zev_resources:reload(zev_error_page_app),
        ?assertEqual(1, prepare_count()),
        {Updated, New} = snapshot(),
        ?assertNotEqual(Initial, Updated),
        ?assertEqual(~"<main>after</main>", body(request(New, get, ~"/absent"))),
        ?assertEqual(~"<main>before</main>", body(request(Old, get, ~"/absent"))),
        ok = file:write_file(File, ~"broken"),
        ?assertMatch({error, {error, {renderer_prepare_failed, custom,
            zev_error_page_renderer, invalid_error_template}}}, zev_resources:reload(zev_error_page_app)),
        ?assertEqual(1, prepare_count()),
        ?assertEqual({Updated, New}, snapshot()),
        ?assertEqual(~"<main>after</main>", body(request(New, get, ~"/absent")))
    after zev:stop(zev_error_page_app), file:del_dir_r(Root) end.

compile(Options) ->
    Templates = #{~"normal" => bbmustache:parse_binary(~"normal"),
        ~"error" => bbmustache:parse_binary(~"error {{data.status}} {{data.error_id}}"),
        ~"layouts/site" => bbmustache:parse_binary(~"<section>{{{content}}}</section>")},
    Views = #{layout => zev_error_page_layout,
        engines => #{mustache => {zev_mustache, #{templates => Templates}}}},
    MergedViews = maps:merge(Views, maps:get(views, Options, #{})),
    zev:compile(zev_error_page_app, (maps:merge(#{port => 0, request_log => false,
        static => false}, Options))#{views => MergedViews}).

error_page() -> zev_view:page(zev_error_page_app, show).
request(App, Method, Path) -> zev_web:handle(App, zev_web:request(Method, Path)).
body(Response) -> iolist_to_binary(maps:get(body, Response)).
snapshot() -> persistent_term:get({zev_resources, zev_error_page_app}).
store_operations() ->
    receive {error_page_store_operation, Operation} -> [Operation | store_operations()]
    after 0 -> [] end.
prepare_count() ->
    receive error_renderer_prepared -> 1 + prepare_count() after 0 -> 0 end.
