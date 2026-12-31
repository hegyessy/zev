-module(zev_live_component_tests).
-include_lib("eunit/include/eunit.hrl").
-export([config/0, routes/0, mount/1, handle_event/3, render/1]).

config() -> #{request_log => false, startup_log => false,
    sessions => #{origin => ~"https://app.test", namespace => ~"live_component"}}.
routes() ->
    Single = zev_live:components(?MODULE, [
        {get, ~"/greeting", fun show/1},
        {get, ~"/titled", fun(Ctx) -> show(Ctx#{data => #{title => ~"<Greeting>"}}) end}
    ]),
    Pair = zev_live:components(#{~"greeting" => ?MODULE,
        ~"private" => #{module => ?MODULE, authorize => fun(_) -> false end}}, [
        {get, ~"/pair", fun(Ctx) ->
            zev_view:response(Ctx, [~"<aside>", zev_live:component(Ctx, ~"greeting"),
                ~"</aside>", zev_live:component(Ctx, ~"private")])
        end}
    ]),
    zev_web:group([zev:browser()], Single ++ Pair).

show(Ctx) ->
    Script = zev_assets:url(Ctx, ~"zev-live.js"),
    zev_view:response(Ctx, zev_view:view(zev_live:component(Ctx), #{scripts => [Script]})).

mount(_) -> {ok, ~"Hello, friend!"}.
handle_event(~"greet", #{~"name" := Name}, _) -> {ok, Name}.
render(#{content := Content, head := Head, data := Data}) ->
    [~"<html><head><title>", zev_view:escape(maps:get(title, Data, ~"Site")),
        ~"</title>", zev_view:content(Head), ~"</head><body><header>Site header</header>",
        zev_view:content(Content), ~"<footer>Site footer</footer></body></html>"];
render(Greeting) -> [~"<p>", zev_view:escape(Greeting), ~"</p>"].

configured_mustache_and_module_layouts_test() -> with_fixture(fun(Views, Static) ->
    [with_app(Views, Static, Layout, fun(Client) ->
        {Response, NextClient} = zev_test:get(Client, ~"/greeting"),
        Html = zev_test:body(Response),
        ?assertMatch(#{status := 200, headers := #{~"cache-control" := ~"no-store"}}, Response),
        [?assertNotEqual(nomatch, binary:match(Html, Text)) || Text <-
            [~"<header>Site header</header>", ~"<footer>Site footer</footer>",
             ~"<p>Hello, friend!</p>", ~"<title>Inherited</title>"]],
        ?assertEqual(1, length(binary:matches(Html, ~"<script"))),
        ?assertNotEqual(nomatch, binary:match(Html,
            ~"<script type=\"module\" src=\"/assets/zev-live.js\"></script>")),
        {Script, _} = zev_test:get(NextClient, ~"/assets/zev-live.js"),
        ?assertMatch(#{status := 200, headers := #{~"content-type" := ~"text/javascript; charset=utf-8"}}, Script),
        {Titled, _} = zev_test:get(NextClient, ~"/titled"),
        ?assertNotEqual(nomatch, binary:match(zev_test:body(Titled), ~"<title>&lt;Greeting&gt;</title>")),
        {Pair, _} = zev_test:get(NextClient, ~"/pair"),
        ?assertMatch(#{status := 200}, Pair),
        ?assertNotEqual(nomatch, binary:match(zev_test:body(Pair),
            ~"<aside><div data-zev-live data-zev-region=\"greeting\"")),
        ?assertEqual(nomatch, binary:match(zev_test:body(Pair), ~"data-zev-region=\"private\"")),
        {match, [Token]} = re:run(Html, ~B/data-zev-csrf="([A-F0-9]+)"/, [{capture, [1], binary}]),
        Connect = iolist_to_binary(json:encode(#{op => ~"connect", document => ~"browser", regions => [~"main"]})),
        Headers = #{~"origin" => ~"https://app.test", ~"content-type" => ~"application/json",
            ~"x-csrf-token" => Token, ~"x-zev-live" => ~"components"},
        {Stream, _} = zev_test:request(NextClient, post, ~"/greeting", #{body => Connect, headers => Headers}),
        ?assertMatch(#{status := 200, stream := _}, Stream),
        {CsrfDenied, _} = zev_test:request(NextClient, post, ~"/greeting",
            #{body => Connect, headers => Headers#{~"x-csrf-token" => ~"invalid"}}),
        ?assertMatch(#{status := 403}, CsrfDenied)
    end) || Layout <- [~"layouts/site", ?MODULE]]
end).

ordinary_response_needs_no_layout_test() -> with_fixture(fun(Views, Static) ->
    with_app(Views, Static, false, fun(Client) ->
        {Response, _} = zev_test:get(Client, ~"/pair"),
        ?assertMatch(#{status := 200}, Response),
        ?assertMatch(<<"<aside><div data-zev-live ", _/binary>>, zev_test:body(Response))
    end)
end).

with_app(Views, Static, Layout, Fun) ->
    {ok, _} = application:ensure_all_started(zev_live),
    Assign = fun(Ctx, Next) -> Next(Ctx#{data => #{title => ~"Inherited"}}) end,
    Options = #{views => #{directory => Views, layout => Layout},
        static => #{directory => Static, public_directory => false, prefix => ~"/assets",
            include => [fun zev_live:assets/0]}, middleware => [Assign]},
    zev_test:with_app(?MODULE, Options, Fun).

with_fixture(Fun) ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-live-component-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Views = filename:join(Root, "views"), Static = filename:join(Root, "static"),
    Layout = filename:join([Views, "layouts", "site.mustache"]),
    ok = filelib:ensure_dir(Layout),
    ok = file:make_dir(Static),
    ok = file:write_file(Layout, ~"<html><head><title>{{data.title}}</title>{{{head}}}</head><body><header>Site header</header>{{{content}}}<footer>Site footer</footer></body></html>"),
    try Fun(Views, Static) after file:del_dir_r(Root) end.
