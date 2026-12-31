-module(zev_export_tests).
-include_lib("eunit/include/eunit.hrl").
-export([config/0, routes/0, get/1, render/1, children/0, database/0]).

config() -> count(config), erlang:get({?MODULE, config}).
routes() -> count(routes), erlang:get({?MODULE, routes}).
children() -> error(export_must_not_start_children).
database() -> error(export_must_not_open_database).

get(Ctx) ->
    {ok, #{data := Posts}} = zev_content:list(Ctx, posts, #{}),
    {render, #{posts => Posts}}.
render(#{data := #{posts := Posts}}) ->
    [[~"<a href=\"", maps:get(url, Post), ~"\">", maps:get(title, Post), ~"</a>"] ||
        Post <- Posts].

public_pages_and_one_resource_snapshot_test() ->
    [with_fixture(fun(Root, Config) ->
        Mutate = fun(#{request := #{path := Path}} = Ctx, Next) ->
            count(requests),
            case Path of
                ~"/" ->
                    write(Root, "views/about.mustache", ~"Changed template"),
                    write(Root, "static/site.css", ~"Changed stylesheet"),
                    write(Root, "posts/published/index.md", ~"# Changed article"),
                    write(Root, "posts/added.md", ~"# Added article");
                _ -> ok
            end,
            Next(Ctx)
        end,
        put({?MODULE, config}, Config#{middleware => [Mutate]}),
        Before = services(),
        Output = filename:join(Root, "output"),
        Manifest = zev:export(?MODULE, Output, #{pages => [~"/", ~"/about", ~"/journal"],
            collections => [posts, posts], prefix => Prefix}),
        ?assertEqual(Before, services()),
        [?assertEqual(1, erlang:get({?MODULE, count, Key})) || Key <- [config, routes, include]],
        ?assertEqual(8, erlang:get({?MODULE, count, requests})),
        ?assertEqual([~"/", ~"/about", ~"/journal", ~"/journal/welcome/"],
            [maps:get(source, E) || E <- maps:get(pages, Manifest)]),
        ?assertEqual([~"/assets/included.js", ~"/assets/site.css", ~"/journal/welcome/cover.png",
            ~"/robots.txt"], [maps:get(source, E) || E <- maps:get(assets, Manifest)]),
        ?assertEqual(~"<p>Original about</p>", read(Output, "about/index.html")),
        ?assertEqual(stylesheet(), read(Output, "assets/site.css")),
        ?assertEqual(~"console.log('included');", read(Output, "assets/included.js")),
        ?assertEqual(<<0, 1, 255>>, read(Output, "journal/welcome/cover.png")),
        ?assertEqual(~"User-agent: *\n", read(Output, "robots.txt")),
        Home = read(Output, "index.html"),
        ?assertNotEqual(nomatch, binary:match(Home, <<"href=\"", Prefix/binary, "/about/\"">>)),
        ?assertNotEqual(nomatch, binary:match(read(Output, "journal/index.html"),
            <<"href=\"", Prefix/binary, "/journal/welcome/\"">>)),
        ?assertNotEqual(nomatch, binary:match(read(Output, "journal/welcome/index.html"), ~"Original article")),
        ?assertEqual(ok, zev_static:validate(Output))
    end) || Prefix <- [<<>>, ~"/project"]].

explicit_pages_do_not_crawl_routes_or_select_collections_test() -> with_fixture(fun(Root, _) ->
    put({?MODULE, routes}, [{get, ~"/only", fun(_) -> zev_http:html(~"<p>Only</p>") end}]),
    Manifest = zev:export(?MODULE, filename:join(Root, "output"), #{pages => [~"/only"]}),
    ?assertEqual([~"/only"], [maps:get(source, E) || E <- maps:get(pages, Manifest)]),
    ?assertEqual(3, length(maps:get(assets, Manifest)))
end).

failed_responses_preserve_previous_export_test() -> with_fixture(fun(Root, Config) ->
    Output = filename:join(Root, "output"),
    Good = fun(_) -> zev_http:html(~"<p>Previous output</p>") end,
    Deny = fun(_, _) -> zev_http:text(403, ~"Private") end,
    put({?MODULE, routes}, [{get, ~"/", Good},
        {get, ~"/redirect", fun(_) -> zev_http:response(302, #{~"location" => ~"/"}, <<>>) end},
        {get, ~"/private", [Deny], Good},
        {get, ~"/error", fun(_) -> error(page_failed) end},
        {get, ~"/cookies", fun(Ctx) -> (Good(Ctx))#{cookies => #{}} end},
        {get, ~"/session", fun(Ctx) -> (Good(Ctx))#{zev_session => []} end},
        {get, ~"/stream", fun(Ctx) -> (Good(Ctx))#{stream => fun() -> error(must_not_run) end} end},
        {get, ~"/gzip", fun(_) -> zev_http:response(200, #{~"content-encoding" => ~"gzip"}, ~"encoded") end},
        {get, ~"/links", fun(_) -> zev_http:html(~"<a href=\"/unlisted\">Missing</a>") end}]),
    _ = zev:export(?MODULE, Output, #{pages => [~"/"]}),
    Before = {read(Output, "index.html"), read(Output, "zev-static.json")},
    lists:foreach(fun({Path, Reason}) ->
        ?assertError({export_response, Path, Reason}, zev:export(?MODULE, Output, #{pages => [Path]})),
        ?assertEqual(Before, {read(Output, "index.html"), read(Output, "zev-static.json")})
    end, [{~"/missing", {status, 404}}, {~"/redirect", {status, 302}},
        {~"/private", {status, 403}}, {~"/error", {error, page_failed}},
        {~"/cookies", {unsupported_fields, [cookies]}},
        {~"/session", {unsupported_fields, [zev_session]}},
        {~"/stream", {unsupported_fields, [stream]}},
        {~"/gzip", {content_encoding, ~"gzip"}}]),
    ?assertError({invalid_export_path, ~"/posts/:slug"},
        zev:export(?MODULE, Output, #{pages => [~"/posts/:slug"]})),
    ?assertError({unexported_link, ~"/links", ~"/unlisted"},
        zev:export(?MODULE, Output, #{pages => [~"/links"]})),
    put({?MODULE, config}, Config#{error_handler => fun(#{error := #{status := Status}}) ->
        zev_http:text(Status, ~"Application error page")
    end}),
    [?assertError({export_response, Path, {status, 500}},
        zev:export(?MODULE, Output, #{pages => [Path]})) || Path <- [~"/error", ~"/session"]],
    ?assertEqual(Before, {read(Output, "index.html"), read(Output, "zev-static.json")})
end).

unsupported_configuration_and_deliberate_public_override_test() -> with_fixture(fun(Root, Config) ->
    Output = filename:join(Root, "output"),
    Sessions = Config#{sessions => #{origin => development}},
    put({?MODULE, config}, Sessions),
    Good = fun(_) -> zev_http:html(~"<p>Public</p>") end,
    put({?MODULE, routes}, [{get, ~"/", Good}, {get, ~"/browser", [zev:browser()], Good}]),
    ?assertError({unsupported_export_configuration, sessions},
        zev:export(?MODULE, Output, #{pages => [~"/"]})),
    ?assertMatch(#{pages := [_]}, zev:export(?MODULE, Output,
        #{pages => [~"/"], overrides => #{sessions => false}})),
    ?assertError({export_response, ~"/browser", {error, browser_sessions_required}},
        zev:export(?MODULE, Output, #{pages => [~"/browser"], overrides => #{sessions => false}})),
    put({?MODULE, config}, Config#{asset_manifest => #{file => filename:join(Root, "manifest.json")}}),
    ?assertError({unsupported_export_configuration, asset_manifest},
        zev:export(?MODULE, Output, #{pages => []}))
end).

invalid_options_and_unicode_collection_path_test() -> with_fixture(fun(Root, _) ->
    Output = filename:join(Root, "output"),
    ?assertError({invalid_option, export, pages, required}, zev:export(?MODULE, Output, #{})),
    ?assertError({invalid_option, export, pages, expected_path_list},
        zev:export(?MODULE, Output, #{pages => ["/"]})),
    ?assertError({invalid_option, export, collections, expected_alias_list},
        zev:export(?MODULE, Output, #{pages => [], collections => [~"posts"]})),
    ?assertError({invalid_option, export, collections, {unknown_collection, absent}},
        zev:export(?MODULE, Output, #{pages => [], collections => [absent]})),
    ?assertError(duplicate_export_destination, zev:export(?MODULE, Output,
        #{pages => [~"/journal/"], collections => [posts]})),
    write(Root, "posts/published/index.md", ~"---\nslug: café\n---\n# Unicode"),
    ok = file:delete(filename:join(Root, "posts/published/cover.png")),
    ?assertError({invalid_export_path, ~"/journal/caf%C3%A9/"},
        zev:export(?MODULE, Output, #{pages => [], collections => [posts]}))
end).

with_fixture(Fun) ->
    Name = "export-" ++ integer_to_list(erlang:unique_integer([positive])),
    Root = filename:join(zev_config:priv_dir(?MODULE), Name),
    write(Root, "views/home.mustache", ~"<a href=\"/about\">About</a><a href=\"/journal\">Journal</a><link rel=\"stylesheet\" href=\"/assets/site.css\"><script src=\"/assets/included.js\"></script>"),
    write(Root, "views/about.mustache", ~"<p>Original about</p>"),
    write(Root, "static/site.css", stylesheet()),
    write(Root, "public/robots.txt", ~"User-agent: *\n"),
    write(Root, "posts/published/index.md", ~"---\ntitle: Original article\nslug: welcome\n---\n# Original article\n\n![Cover](cover.png)"),
    write(Root, "posts/published/cover.png", <<0, 1, 255>>),
    write(Root, "posts/draft/index.md", ~"---\ndraft: true\n---\n# Draft"),
    write(Root, "posts/draft/cover.png", ~"private draft bytes"),
    Config = #{request_log => false, startup_log => false,
        views => #{directory => filename:join(Root, "views")},
        static => #{directory => filename:join(Root, "static"), prefix => ~"/assets",
            public_directory => filename:join(Root, "public"), include => [fun() ->
                count(include), #{~"included.js" => ~"console.log('included');"}
            end]},
        content => #{posts => #{directory => list_to_binary("priv/" ++ Name ++ "/posts"),
            path => ~"/journal/:entry", index => ?MODULE}}},
    put({?MODULE, config}, Config),
    put({?MODULE, routes}, [{get, ~"/", zev_view:page(~"home")},
        {get, ~"/about", zev_view:page(~"about")}]),
    try Fun(Root, Config)
    after
        file:del_dir_r(Root),
        [erase(Key) || {Key, _} <- erlang:get(), is_tuple(Key), element(1, Key) =:= ?MODULE]
    end.

count(Key) ->
    Counter = {?MODULE, count, Key},
    put(Counter, case erlang:get(Counter) of undefined -> 1; N -> N + 1 end).

stylesheet() -> binary:copy(~"body { color: black; }\n", 100).
services() ->
    Running = application:which_applications(),
    [lists:keyfind(App, 1, Running) ||
        App <- [zev, cowboy, zev_session_memory, zev_live, epgsql, poolboy]].
write(Root, Relative, Bytes) ->
    Path = filename:join(Root, Relative),
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, Bytes).
read(Root, Relative) ->
    {ok, Bytes} = file:read_file(filename:join(Root, Relative)),
    Bytes.
