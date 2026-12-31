-module(zev_template_layout_tests).
-include_lib("eunit/include/eunit.hrl").

body(Response) -> iolist_to_binary(maps:get(body, Response)).

template_layout_matches_module_layout_test() ->
    Config = template_layout_config(),
    Ctx = #{view => Config, state => #{}},
    Options = #{data => #{title => ~"<page>&", text => ~"<body>"},
        styles => [~"/site.css?x=1&y=2"],
        scripts => [~"/page.js?x=1&label=\"safe\""]},
    Handler = zev_view:page(~"page", Options),
    Html = body(Handler(Ctx)),
    ?assertEqual(Html, body(Handler(Ctx#{view => Config#{layout => zev_mustache_template_layout}}))),
    ?assertEqual(~"<html><title>&lt;page&gt;&amp;</title><link rel=\"stylesheet\" href=\"/site.css?x=1&amp;y=2\">\n<script type=\"module\" src=\"/page.js?x=1&amp;label=&quot;safe&quot;\"></script>\n<main><b>&lt;body&gt;</b></main></html>", Html),
    %% Fixed templates and page-module presentations both accept binary overrides.
    Override = zev_view:page(~"page", Options#{layout => ~"layouts/alt"}),
    ?assertEqual(~"<aside><b>&lt;body&gt;</b></aside>", body(Override(Ctx))),
    Page = zev_view:page(zev_template_layout_fixture),
    PageCtx = Ctx#{request => #{method => ~"GET"},
        state => #{presentation => #{engine => custom, layout => ~"layouts/alt"}}},
    ?assertEqual(~"<aside>custom:&lt;test&gt;</aside>", body(Page(PageCtx))),
    Disabled = zev_view:page(~"page", Options#{layout => false}),
    ?assertEqual(~"<b>&lt;body&gt;</b>", body(Disabled(Ctx))),
    ?assertEqual(~"<b>&lt;body&gt;</b>", iolist_to_binary(zev_view:content(
        zev_view:fragment(Ctx#{data => maps:get(data, Options)}, ~"page")))).

template_layout_uses_default_engine_and_page_metadata_test() ->
    Config = template_layout_config(),
    Ctx = #{view => Config, state => #{}},
    %% The page uses a second registered renderer; the layout stays on Mustache.
    Handler = zev_view:page(~"main", #{engine => custom, data => #{text => ~"<body>"}}),
    Html = body(Handler(Ctx)),
    ?assertEqual(~"<html><title>metadata &lt;title&gt;</title><script type=\"module\" src=\"/metadata.js\"></script>\n<main>custom:&lt;body&gt;</main></html>", Html),
    ?assertEqual(Html, body(Handler(Ctx#{view => Config#{layout => zev_mustache_template_layout}}))),
    Explicit = zev_view:page(~"main", #{engine => custom,
        data => #{text => ~"<body>", title => ~"explicit <title>"}, scripts => []}),
    ?assertEqual(~"<html><title>explicit &lt;title&gt;</title><main>custom:&lt;body&gt;</main></html>",
        body(Explicit(Ctx))),
    %% The same binary layout contract works when the default is another adapter.
    Custom = Config#{engine => custom},
    CustomHandler = zev_view:page(~"page", #{engine => mustache, data => #{text => ~"<body>", title => ~"<explicit>"}}),
    CustomHtml = body(CustomHandler(Ctx#{view => Custom})),
    ?assertEqual(~"<custom>custom:&lt;explicit&gt;<b>&lt;body&gt;</b></custom>", CustomHtml),
    ?assertEqual(CustomHtml, body(CustomHandler(Ctx#{view => Custom#{layout => zev_mustache_template_layout}}))).

template_layout_errors_test() ->
    Ctx = #{view => template_layout_config(), state => #{}},
    Handler = zev_view:page(~"page", #{layout => ~"missing"}),
    ?assertError({unknown_template, ~"missing"}, Handler(Ctx)),
    ?assertError({unknown_renderer, missing},
        (zev_view:page(~"page", #{engine => mustache}))(Ctx#{view =>
            (template_layout_config())#{engine => missing}})),
    [?assertError({invalid_option, view, layout, expected_atom_binary_or_false},
        zev_view:middleware(#{layout => Invalid})) || Invalid <- [[], #{}, 42]],
    ?assertError({invalid_option, view, layout, expected_atom_binary_or_false},
        (zev_view:page(~"page", #{layout => []}))(Ctx)),
    ?assertError({missing_module, zev_missing_layout},
        zev_view:middleware(#{layout => zev_missing_layout})),
    ?assertError({missing_callback, zev_http, render, 1},
        zev_view:middleware(#{layout => zev_http})),
    %% A template used for both boundaries is no active cycle: the page finished.
    ?assertEqual(~"<aside><aside></aside></aside>", body(
        (zev_view:page(~"layouts/alt", #{layout => ~"layouts/alt"}))(Ctx))).

layout_cannot_select_another_layout_test() ->
    Ctx = #{view => (template_layout_config())#{layout => zev_mustache_template_layout}},
    Handler = zev_view:page(~"page"),
    [?assertError(nested_layouts_not_supported,
        Handler(Ctx#{state => #{layout_options => #{layout => Layout}}})) ||
        Layout <- [zev_mustache_template_layout, ~"layouts/alt"]],
    ?assertEqual(~"<html><title></title><main><b></b></main></html>",
        body(Handler(Ctx#{state => #{layout_options => #{layout => false}}}))).

template_layout_config() ->
    Sources = #{~"page" => ~"<b>{{data.text}}</b>",
        ~"layouts/site" => ~"<html><title>{{data.title}}</title>{{head}}<main>{{content}}</main></html>",
        ~"layouts/alt" => ~"<aside>{{content}}</aside>"},
    Mustache = #{templates => maps:map(fun(_, Source) -> bbmustache:parse_binary(Source) end, Sources)},
    #{engine => mustache, layout => ~"layouts/site", engines => #{
        mustache => {zev_mustache, Mustache},
        custom => {zev_template_layout_fixture, #{prefix => ~"custom:",
            metadata => #{title => ~"metadata <title>", scripts => [~"/metadata.js"]}}}}}.
