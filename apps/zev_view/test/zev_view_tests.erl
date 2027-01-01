-module(zev_view_tests).
-include_lib("eunit/include/eunit.hrl").
-export([show/1, render/1]).

%% An action-only page reuses the renderer fixture without method callbacks.
show(#{state := #{action := Action}} = Ctx) -> Action(Ctx);
show(Ctx) -> zev_view_fixture:get(Ctx).
render(Ctx) -> zev_view_fixture:render(Ctx).

config() ->
    #{engine => first, layout => zev_view_test_layout,
      engines => #{first => {zev_view_fixture, #{prefix => <<"one:">>}},
                   second => {zev_view_fixture, #{prefix => <<"two:">>}}}}.

app(State) ->
    StateMiddleware = fun(Ctx, Next) -> Next(Ctx#{state => State}) end,
    zev_web:compile([{get, <<"/">>, zev_view:page(zev_view_fixture)},
                     {post, <<"/">>, zev_view:page(zev_view_fixture)}],
                    [StateMiddleware, zev_view:middleware(config())]).

response(State) -> zev_web:handle(app(State), zev_web:request(get, <<"/">>)).
body(Response) -> iolist_to_binary(maps:get(body, Response)).

escape_iodata_test() ->
    [begin
        Input = [C, [~"Zoë", [C, ~"東京"]] | <<C>>],
        ?assertEqual(reference_escape(Input), zev_view:escape(Input))
    end || C <- "&<>\"'"],
    ?assertError(badarg, zev_view:escape([~"text" | invalid])).

escape_bytes_test() ->
    rand:seed(exsss, {1, 2, 3}),
    [begin
        Bytes = rand:bytes(Size),
        ?assertEqual(reference_escape(Bytes), zev_view:escape(Bytes))
    end || Size <- lists:seq(0, 512)],
    [begin
        Value = binary:copy(<<C>>, Size),
        ?assertEqual(reference_escape(Value), zev_view:escape(Value))
    end || Size <- [223, 224, 225], C <- [$&, $<, $>, $", $', 0, 255]].

%% Original implementation, including the order of replacements.
reference_escape(Input) ->
    lists:foldl(fun({From, To}, Acc) -> binary:replace(Acc, From, To, [global]) end,
        iolist_to_binary(Input), [{~"&", ~"&amp;"}, {~"<", ~"&lt;"}, {~">", ~"&gt;"},
            {~"\"", ~"&quot;"}, {~"'", ~"&#39;"}]).

explicit_action_is_validated_without_execution_test() ->
    ?assertError({missing_module, zev_missing_action_module},
        zev_view:page(zev_missing_action_module, show)),
    ?assertError({missing_callback, zev_http, render, 1}, zev_view:page(zev_http, response)),
    ?assertError({missing_callback, ?MODULE, missing_action, 1}, zev_view:page(?MODULE, missing_action)),
    ?assertError({missing_page_handler, ?MODULE}, zev_view:page(?MODULE)),
    ?assertError(function_clause, zev_view:page(?MODULE, ~"show")),
    Counter = atomics:new(1, []),
    Handler = zev_view:page(?MODULE, show),
    ?assertEqual(0, atomics:get(Counter, 1)),
    Response = Handler(#{state => #{action => fun(_) ->
        atomics:add(Counter, 1, 1), zev_http:text(~"called")
    end}}),
    ?assertMatch(#{status := 200, body := ~"called"}, Response),
    ?assertEqual(1, atomics:get(Counter, 1)).

explicit_action_preserves_rendering_and_effects_test() ->
    Effects = [{put, notice, ~"saved"}],
    State = #{visitor => ~"Ada", response_options => #{status => 422,
        headers => #{~"x-action" => ~"show"}, scripts => [~"/action.js"],
        response_metadata => #{zev_session => Effects}}},
    Handler = zev_view:page(?MODULE, show),
    Response = Handler(#{state => State, view => config()}),
    ?assertMatch(#{status := 422, headers := #{~"x-action" := ~"show"}, zev_session := Effects}, Response),
    ?assertNotEqual(nomatch, binary:match(body(Response), ~"<layout>one:&lt;test&gt;")),
    ?assertNotEqual(nomatch, binary:match(body(Response), ~"<script type=\"module\" src=\"/action.js\"></script>")),
    Direct = zev_http:redirect(~"/elsewhere"),
    ?assertEqual(Direct, Handler(#{state => #{direct => Direct}})),
    Invalid = Direct#{headers => #{~"set-cookie" => ~"invalid"}},
    ?assertError(invalid_response_header, Handler(#{state => #{direct => Invalid}})),
    ?assertError({invalid_option, view, options, {unknown_keys, [state]}},
        Handler(#{state => #{response_options => #{state => #{}}}, view => config()})).

explicit_action_methods_are_selected_by_the_router_test() ->
    Counter = atomics:new(1, []),
    State = fun(Ctx, Next) -> Next(Ctx#{state => #{action => fun(#{route := Route}) ->
        atomics:add(Counter, 1, 1), zev_http:text(maps:get(method, Route))
    end}}) end,
    Handler = zev_view:page(?MODULE, show),
    App = zev_web:compile([{get, ~"/members", Handler},
        {head, ~"/explicit", Handler}], [State]),
    ?assertMatch(#{body := ~"GET"}, zev_web:handle(App, zev_web:request(head, ~"/members"))),
    ?assertMatch(#{body := ~"HEAD"}, zev_web:handle(App, zev_web:request(head, ~"/explicit"))),
    ?assertMatch(#{status := 405}, zev_web:handle(App, zev_web:request(post, ~"/members"))),
    ?assertMatch(#{status := 204}, zev_web:handle(App, zev_web:request(options, ~"/members"))),
    ?assertMatch(#{status := 404}, zev_web:handle(App, zev_web:request(get, ~"/missing"))),
    ?assertEqual(2, atomics:get(Counter, 1)).

default_layout_and_escaping_test() ->
    Response = response(#{visitor => <<"Ada">>}),
    ?assertMatch(#{status := 200, headers := #{<<"content-type">> := <<"text/html; charset=utf-8">>}}, Response),
    ?assertEqual(<<"<layout>one:&lt;test&gt;<title>&lt;test&gt;</title>Ada</layout>">>, body(Response)).

layout_override_test() ->
    ?assertEqual(<<"<alt>one:&lt;test&gt;</alt>">>,
        body(response(#{presentation => #{layout => zev_view_alt_layout}}))),
    ?assertEqual(<<"one:&lt;test&gt;">>, body(response(#{presentation => #{layout => false}}))).

binary_layout_with_registered_renderer_test() ->
    Config = (config())#{layout => ~"layouts/site"},
    Ctx = #{view => Config, state => #{}},
    Options = #{engine => second, data => #{text => ~"<body>", title => ~"<title>"},
        scripts => [~"/page.js?x=1&y=2"]},
    Handler = zev_view:page(~"main", Options),
    Html = body(Handler(Ctx)),
    ?assertEqual(~"<custom>one:&lt;title&gt;<script type=\"module\" src=\"/page.js?x=1&amp;y=2\"></script>\ntwo:&lt;body&gt;</custom>", Html),
    ?assertEqual(Html, body(Handler(Ctx#{view => Config#{layout => zev_view_fixture}}))),
    ?assertEqual(~"<alt>two:&lt;body&gt;</alt>", body(
        (zev_view:page(~"main", Options#{layout => ~"layouts/alt"}))(Ctx))),
    ?assertEqual(~"two:&lt;body&gt;", body(
        (zev_view:page(~"main", Options#{layout => false}))(Ctx))).

template_layout_keeps_active_render_checks_test() ->
    Config = #{engine => first, layout => ~"cycle", engines => #{
        first => {zev_composition_fixture, #{other => second}},
        second => {zev_composition_fixture, #{other => first}},
        depth => {zev_composition_fixture, #{engine => depth}}}},
    Ctx = #{view => Config},
    ?assertError({render_cycle, [{first, ~"cycle"}, {second, ~"cycle"}, {first, ~"cycle"}]},
        (zev_view:page(~"leaf"))(Ctx)),
    Depth = Config#{engine => depth, layout => ~"depth/0"},
    try (zev_view:page(~"leaf"))(Ctx#{view => Depth}) of
        _ -> ?assert(false)
    catch error:{render_depth_exceeded, Chain} ->
        ?assertEqual(33, length(Chain)),
        ?assertEqual({depth, ~"depth/0"}, hd(Chain))
    end.

renderer_override_preserves_layout_test() ->
    ?assertEqual(<<"<layout>two:&lt;test&gt;<title>&lt;test&gt;</title>visitor</layout>">>,
        body(response(#{presentation => #{engine => second}}))).

plain_html_uses_default_layout_test() ->
    ?assertEqual(<<"<layout>plain html<title>&lt;test&gt;</title>visitor</layout>">>,
        body(response(#{plain => true}))).

rendered_response_uses_layout_data_and_trusted_head_test() ->
    Ctx = #{view => (config())#{layout => ~"layouts/site"}, data => #{title => ~"<explicit>"}},
    Head = {zev_html, ~"<script src=\"/live.js\" defer></script>"},
    Presentation = zev_view:view(~"<p>body</p>", #{styles => [~"/site.css"],
        scripts => [~"/site.js"], head => Head}),
    Expected = ~"<custom>one:&lt;explicit&gt;<link rel=\"stylesheet\" href=\"/site.css\">\n<script type=\"module\" src=\"/site.js\"></script>\n<script src=\"/live.js\" defer></script><p>body</p></custom>",
    Response = zev_view:response(Ctx, Presentation),
    ?assertEqual(Expected, body(Response)),
    ?assertEqual(Response#{status := 422}, zev_view:response(Ctx, 422, Presentation)),
    ?assertEqual(~"<p>body</p>", body(zev_view:response(Ctx,
        zev_view:view(~"<p>body</p>", #{layout => false, head => Head})))),
    ?assertEqual(~"plain", body(zev_view:response(#{}, ~"plain"))),
    ?assertError(expected_rendered_content, zev_view:view(~"body", #{head => ~"untrusted"})),
    MetadataCtx = Ctx#{view => (maps:get(view, Ctx))#{engines => #{first =>
        {zev_view_fixture, #{prefix => ~"one:", metadata => #{title => ~"default", text => ~"fallback"}}}}}},
    Result = zev_view:template(MetadataCtx#{data => #{text => ~"body"}}, ~"main"),
    ?assertNotEqual(nomatch, binary:match(body(zev_view:response(MetadataCtx, Result)),
        ~"one:&lt;explicit&gt;")).

direct_response_bypasses_views_test() ->
    ?assertMatch(#{status := 303, body := <<>>, headers := #{<<"location">> := <<"/elsewhere">>}},
        response(#{direct => zev_http:redirect(<<"/elsewhere">>)})).

post_response_options_test() ->
    Response = zev_web:handle(app(#{}), zev_web:request(post, <<"/">>)),
    ?assertMatch(#{status := 422, headers := #{<<"x-page">> := <<"post">>}}, Response),
    ?assertNotEqual(nomatch, binary:match(body(Response), <<"one:invalid">>)).

exported_callbacks_do_not_expose_routes_test() ->
    App = zev_web:compile([{get, <<"/">>, zev_view:page(zev_view_fixture)}]),
    ?assertMatch(#{status := 405}, zev_web:handle(App, zev_web:request(post, <<"/">>))).

head_uses_matched_route_method_test() ->
    %% The fixture has head/1, but the route only registers GET.
    Response = zev_web:handle(app(#{}), zev_web:request(head, <<"/">>)),
    ?assertEqual(body(response(#{})), body(Response)),
    App = zev_web:compile([{head, <<"/">>, zev_view:page(zev_view_fixture)}],
        [zev_view:middleware(config())]),
    Explicit = zev_web:handle(App, zev_web:request(head, <<"/">>)),
    ?assertNotEqual(nomatch, binary:match(body(Explicit), <<"explicit head">>)).

fragment_never_gets_layout_test() ->
    Ctx = #{view => config(), data => #{text => <<"fragment">>}},
    ?assertEqual(<<"one:fragment">>, iolist_to_binary(zev_view:content(zev_view:fragment(Ctx, <<"main">>)))),
    ?assertError(expected_rendered_content, zev_view:content(<<"untrusted">>)).

malformed_options_are_value_free_test() ->
    Secret = <<"secret-view-option">>,
    Cases = [{fun() -> zev_view:middleware(Secret) end, view, options, expected_map},
        {fun() -> zev_view:middleware((config())#{engines => #{first => Secret}}) end,
            view, engines, expected_renderer_registration},
        {fun() -> zev_view:middleware(#{engines => #{Secret => {zev_view_fixture, #{}}}}) end,
            view, engines, expected_renderer_registration},
        {fun() -> zev_view:middleware((config())#{engine => Secret}) end,
            view, engine, expected_atom},
        {fun() -> zev_view:page(<<"main">>, #{data => Secret}) end, view, data, expected_map}],
    [try Call() of _ -> error(expected_exception)
     catch error:Reason:Stack ->
        ?assertEqual({invalid_option, Scope, Key, Expected}, Reason),
        ?assertEqual(nomatch, binary:match(term_to_binary({Reason, Stack}), Secret))
     end || {Call, Scope, Key, Expected} <- Cases].

invalid_renderer_metadata_test() ->
    Secret = ~"private-metadata",
    {module, zev_view_fixture} = code:ensure_loaded(zev_view_fixture),
    Options = #{metadata => Secret},
    Ctx = #{view => #{engine => first, engines => #{first => {zev_view_fixture, Options}}}},
    try zev_view:template(Ctx, ~"main") of
        _ -> ?assert(false)
    catch error:{invalid_renderer_metadata, zev_view_fixture}:Stack ->
        ?assertEqual(nomatch, binary:match(term_to_binary(Stack), Secret))
    end.

response_options_validation_test() ->
    Handler = zev_view:page(zev_view_fixture),
    Cases = [{[], view, options, expected_map},
        {#{status => 99}, view, status, {expected_integer_range, 200, 599}},
        {#{headers => []}, view, headers, expected_map},
        {#{response_metadata => []}, response_metadata, options, expected_map},
        {#{response_metadata => #{other => true}}, response_metadata, options, {unknown_keys, [other]}}],
    [?assertError({invalid_option, Scope, Key, Expected},
        Handler(#{request => #{method => <<"GET">>}, state => #{response_options => Options},
            view => config()})) || {Options, Scope, Key, Expected} <- Cases].

configuration_errors_test() ->
    ?assertError({missing_callback, zev_http, render, 1}, zev_view:page(zev_http)),
    ?assertError({invalid_option, view, options, {unknown_keys, [typo]}}, zev_view:middleware(#{typo => true})),
    ?assertError({unknown_renderer, missing},
        zev_view:template(#{view => config()}, <<"main">>, #{engine => missing})).

handler_cannot_replace_state_test() ->
    Response = response(#{response_options => #{state => #{visitor => <<"forged">>}}}),
    ?assertMatch(#{status := 500}, Response).

explicit_fragment_context_test() ->
    Parent = #{data => #{private => <<"parent">>, label => <<"old">>},
        content => {zev_html, <<"outer page">>}, head => {zev_html, ~"outer scripts"},
        state => #{site => <<"shared">>},
        request => #{method => <<"GET">>}, params => #{<<"id">> => <<"42">>},
        assets => #{css => <<"/static/app.css">>}, custom => preserved,
        '$zev_render_stack' => [{first, <<"parent">>}]},
    Inputs = #{label => <<"new">>},
    [begin
        Expected = (maps:without([content, head], Parent))#{data => Data},
        Inspect = fun(Child) ->
            ?assertEqual(Expected#{'$zev_render_stack' =>
                [{first, <<"inspect">>}, {first, <<"parent">>}]}, maps:remove(view, Child)),
            ?assertEqual({zev_view_fixture, #{prefix => <<"prepared:">>}},
                zev_view:renderer(Child, second)),
            ?assertMatch(#{engine := first, layout := zev_view_test_layout}, maps:get(view, Child)),
            <<"component">>
        end,
        Ctx = Parent#{view => #{engine => first, layout => zev_view_test_layout,
            engines => #{first => {zev_composition_fixture, #{inspect => Inspect}},
                         second => {zev_view_fixture, #{prefix => <<"prepared:">>}}}}},
        Fragment = zev_view:fragment(Ctx, <<"inspect">>, Data, #{}),
        ?assertEqual(<<"component">>, zev_view:content(Fragment))
    end || Data <- [Inputs, #{}]],
    ?assertError(function_clause, zev_view:fragment(Parent, <<"inspect">>, [], #{})),
    ?assertError({invalid_option, view, options, {unknown_keys, [layout]}},
        zev_view:fragment(Parent, <<"inspect">>, Inputs, #{layout => false})).

recursive_engine_calls_are_bounded_test_() ->
    [?_test(recursive_engine_calls_are_bounded(Explicit)) || Explicit <- [false, true]].

recursive_engine_calls_are_bounded(Explicit) ->
    Ctx = #{view => #{engine => first, engines => #{
        first => {zev_composition_fixture, #{other => second, explicit => Explicit}},
        second => {zev_composition_fixture, #{other => first, explicit => Explicit}},
        depth => {zev_composition_fixture, #{engine => depth, explicit => Explicit}}}}},
    ?assertError({render_cycle, [{first, <<"cycle">>}, {second, <<"cycle">>}, {first, <<"cycle">>}]},
        zev_view:fragment(Ctx, <<"cycle">>)),
    try zev_view:fragment(Ctx, <<"depth/0">>, #{engine => depth}) of
        _ -> ?assert(false)
    catch error:{render_depth_exceeded, Chain} -> ?assertEqual(33, length(Chain)) end,
    ?assertEqual(<<"leafleaf">>, iolist_to_binary(zev_view:content(
        zev_view:fragment(Ctx, <<"siblings">>)))).

fixed_template_handler_test() ->
    Ctx = #{view => config(), state => #{visitor => <<"Ada">>}},
    Handler = zev_view:page(<<"main">>, #{data => #{text => <<"<test>">>}}),
    ?assertEqual(body(response(#{visitor => <<"Ada">>})), body(Handler(Ctx))),
    ?assertEqual({zev_view_fixture, #{prefix => <<"one:">>}}, zev_view:renderer(Ctx, first)),
    ?assertError({invalid_option, view, options, {unknown_keys, [status]}}, zev_view:page(<<"main">>, #{status => 201})).

page_assets_are_escaped_and_scoped_test() ->
    Options = #{styles => [~"/static/chart.css?v=1&theme=dark"],
        scripts => [~"/static/chart.js?label=\"safe\"", ~"https://example.test/extra.js"]},
    Html = body(response(#{response_options => Options})),
    ?assertNotEqual(nomatch, binary:match(Html,
        ~"<link rel=\"stylesheet\" href=\"/static/chart.css?v=1&amp;theme=dark\">")),
    ?assertNotEqual(nomatch, binary:match(Html,
        ~"<script type=\"module\" src=\"/static/chart.js?label=&quot;safe&quot;\"></script>")),
    ?assertNotEqual(nomatch, binary:match(Html,
        ~"<script type=\"module\" src=\"https://example.test/extra.js\"></script>")),
    ?assertEqual(nomatch, binary:match(body(response(#{})), ~"<script")),
    ?assertEqual(nomatch, binary:match(body(response(#{presentation => Options#{layout => false}})), ~"<script")),
    Ctx = #{view => config(), data => #{text => ~"fragment"}},
    ?assertEqual(~"one:fragment", iolist_to_binary(zev_view:content(
        zev_view:fragment(Ctx, ~"main")))).

page_asset_precedence_test() ->
    State = #{response_options => #{scripts => [~"/callback.js"], styles => [~"/callback.css"]},
        presentation => #{scripts => [~"/presentation.js"], styles => []}},
    Html = body(response(State)),
    ?assertNotEqual(nomatch, binary:match(Html, ~"/presentation.js")),
    ?assertEqual(nomatch, binary:match(Html, ~"/callback.js")),
    ?assertEqual(nomatch, binary:match(Html, ~"/callback.css")),
    Config = (config())#{engines => #{first => {zev_view_fixture,
        #{prefix => ~"one:", metadata => #{scripts => [~"/default.js"]}}}}},
    Ctx = #{view => Config, state => #{}},
    Handler = zev_view:page(~"main", #{data => #{text => ~"fixed"}}),
    ?assertNotEqual(nomatch, binary:match(body(Handler(Ctx)), ~"/default.js")),
    Override = zev_view:page(~"main", #{data => #{text => ~"fixed"}, scripts => [~"/fixed.js"]}),
    OverrideHtml = body(Override(Ctx)),
    ?assertNotEqual(nomatch, binary:match(OverrideHtml, ~"/fixed.js")),
    ?assertEqual(nomatch, binary:match(OverrideHtml, ~"/default.js")),
    Plain = body(response(#{plain => true, response_options => #{scripts => [~"/plain.js"]}})),
    ?assertNotEqual(nomatch, binary:match(Plain, ~"/plain.js")),
    ?assertMatch({zev_view, _, #{styles := [_]}}, zev_view:view(~"body", #{styles => [~"/view.css"]})).

page_asset_validation_test() ->
    Invalid = [~"javascript:alert(1)", ~"//example.test/script.js", ~"/\\example.test/script.js",
        ~"/script\n.js", ~"", "list.js", 42],
    [?assertError({invalid_option, view, scripts, expected_url_list},
        zev_view:view(~"body", #{scripts => [Url]})) || Url <- Invalid],
    ?assertError({invalid_option, view, styles, expected_url_list},
        zev_view:view(~"body", #{styles => ~"/site.css"})).
