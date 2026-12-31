-module(zev_static_tests).
-include_lib("eunit/include/eunit.hrl").

public_assets_export_test() ->
    with_directory(fun(Directory) ->
        Entries = [{asset, ~"/robots.txt"}, {asset, ~"/.well-known/security.txt"}],
        Render = fun(Path) -> Path end,
        lists:foreach(fun(Prefix) ->
            #{assets := Assets} = zev_static:export(Directory, Entries, Render, #{prefix => Prefix}),
            ?assertEqual(~"/.well-known/security.txt", read(Directory, ".well-known/security.txt")),
            ?assertEqual([<<Prefix/binary, "/robots.txt">>,
                <<Prefix/binary, "/.well-known/security.txt">>],
                [maps:get(url, A) || A <- Assets]),
            ?assertEqual(ok, zev_static:validate(Directory))
        end, [<<>>, ~"/project"]),
        lists:foreach(fun(Path) ->
            ?assertError({invalid_export_path, Path},
                zev_static:export(Directory, [{asset, Path}], Render))
        end, [~"/.env", ~"/.well-known/../escape", ~"/.well-known/./secret",
            ~"/.well-known/.secret", ~"/nested/.well-known/security.txt"])
    end).

independent_export_test() ->
    with_directory(fun(Directory) ->
        lists:foreach(fun(Prefix) ->
            Destination = case Prefix of <<>> -> Directory; _ -> unicode:characters_to_binary(Directory) end,
            Manifest = zev_static:export(Destination, entries(), fun render/1, #{prefix => Prefix}),
            ?assertEqual(3, length(maps:get(pages, Manifest))),
            ?assertEqual(ok, zev_static:validate(Directory)),
            ?assertEqual({ok, <<>>}, file:read_file(filename:join(Directory, ".nojekyll"))),
            Home = read(Directory, "index.html"),
            contains(Home, <<"href=\"", Prefix/binary, "/articles/first/?q=a&amp;b=c#intro\"">>),
            contains(Home, <<"src=\"", Prefix/binary, "/assets/images/photo.png\"">>),
            contains(Home, <<"&lt;a href=\"/articles/first\"&gt;{{data.name}}&lt;/a&gt;">>),
            contains(Home, <<"<!-- href=\"/not-an-export\" -->">>),
            ?assertEqual(<<0, 1, 2, 255>>, read(Directory, "assets/images/photo.png")),
            contains(read(Directory, "articles/first/index.html"),
                <<"href=\"", Prefix/binary, "/articles/second/\"">>)
        end, [<<>>, <<"/zev">>])
    end).

at_sign_asset_test() ->
    with_directory(fun(Directory) ->
        Render = fun
            (<<"/">>) -> <<"<link rel='stylesheet' href='/assets/site.css'><img src='/assets/icon@2x.png'>">>;
            (<<"/assets/site.css">>) -> <<"body { background: url(icon@2x.png); }">>;
            (<<"/assets/icon@2x.png">>) -> <<0, 1, 2>>
        end,
        _ = zev_static:export(Directory, [{page, <<"/">>}, {asset, <<"/assets/site.css">>},
            {asset, <<"/assets/icon@2x.png">>}], Render),
        ?assertEqual(<<0, 1, 2>>, read(Directory, "assets/icon@2x.png")),
        ?assertEqual(ok, zev_static:validate(Directory))
    end).

invalid_output_and_failed_rebuild_test() ->
    with_directory(fun(Directory) ->
        _ = zev_static:export(Directory, entries(), fun render/1),
        Before = read(Directory, "index.html"),
        ?assertException(error, {unexported_link, _, _},
            zev_static:export(Directory, [{page, <<"/">>}],
                fun(_) -> <<"<a href='/missing'>Missing</a>">> end)),
        ?assertEqual(Before, read(Directory, "index.html")),
        ?assertError(render_failed, zev_static:export(Directory, entries(),
            fun(_) -> error(render_failed) end)),
        ?assertEqual(Before, read(Directory, "index.html")),
        ok = file:write_file(filename:join(Directory, "stale.html"), <<"Old file">>),
        _ = zev_static:export(Directory, entries(), fun render/1),
        ?assertNot(filelib:is_regular(filename:join(Directory, "stale.html"))),
        ?assertException(error, {invalid_path_prefix, _},
            zev_static:export(Directory, entries(), fun render/1, #{prefix => <<"/bad/">>})),
        ?assertError(duplicate_export_destination,
            zev_static:export(Directory, [{page, <<"/one">>}, {asset, <<"/one/index.html">>}], fun render/1)),
        lists:foreach(fun(Path) ->
            ?assertError({invalid_export_path, Path},
                zev_static:export(Directory, [{page, Path}], fun render/1))
        end, [<<"/../escape">>, <<"/docs/:slug">>, <<"/%2e%2e/escape">>, <<"//host">>]),
        ?assertEqual(Before, read(Directory, "index.html"))
    end),
    with_directory(fun(Directory) ->
        ok = file:make_dir(Directory),
        ok = file:write_file(filename:join(Directory, "keep.txt"), <<"Keep me">>),
        ?assertException(error, _, zev_static:export(Directory, entries(), fun render/1)),
        ?assertEqual(<<"Keep me">>, read(Directory, "keep.txt"))
    end).

validate_artifact_test() ->
    with_directory(fun(Directory) ->
        _ = zev_static:export(Directory, entries(), fun render/1),
        Page = filename:join(Directory, "index.html"),
        Original = read(Directory, "index.html"),
        lists:foreach(fun({Html, Error}) ->
            ok = file:write_file(Page, Html),
            ?assertException(error, {Error, _, _}, zev_static:validate(Directory))
        end, [{<<"<a href='/missing/'>Missing</a>">>, missing_export_destination},
              {<<"<a href='/articles/first/#missing'>Missing</a>">>, missing_export_anchor}]),
        ok = file:write_file(Page, Original),
        ok = file:delete(filename:join(Directory, "assets/images/photo.png")),
        ?assertException(error, _, zev_static:validate(Directory))
    end).

markup_test() ->
    Original = <<"<p title=\"a > b href='/not-a-link'\">Text</p>"
        "<a href='/a?x=1&amp;y=2'>Link</a><pre>&lt;a href='/a'&gt;</pre>"
        "<!-- <a href='/ignore'> -->">>,
    Result = zev_static_html:map_links(Original, fun(Value) ->
        ?assertEqual(<<"/a?x=1&y=2">>, Value), <<"/base/a/?x=1&y=2">>
    end),
    ?assertEqual(binary:replace(Original, <<"href='/a?x=1&amp;y=2'">>,
        <<"href='/base/a/?x=1&amp;y=2'">>), Result),
    ?assertEqual(#{ids => [<<"A&B">>], links => [<<"#A&B">>]},
        zev_static_html:inspect(<<"<p id='A&amp;B'><a href='#A&#38;B'>Text</a></p>">>)),
    ?assertError(duplicate_html_id, zev_static_html:inspect(<<"<i id='x'></i><b id='x'></b>">>)).

script_text_test() ->
    Html = <<"<script src='/app.js'>const example = `<a href='/untouched'>`;</script>">>,
    ?assertEqual(#{ids => [], links => [<<"/app.js">>]}, zev_static_html:inspect(Html)),
    ?assertEqual(binary:replace(Html, <<"src='/app.js'">>, <<"src='/project/app.js'">>),
        zev_static_html:map_links(Html, fun(Value) -> <<"/project", Value/binary>> end)).

entries() -> [{page, <<"/">>}, {page, <<"/articles/first">>}, {page, <<"/articles/second">>},
    {asset, <<"/assets/site.css">>}, {asset, <<"/assets/images/photo.png">>}].

render(<<"/">>) ->
    <<"<!doctype html><link rel='stylesheet' href='/assets/site.css'>"
      "<a href=\"/articles/first/?q=a&amp;b=c#intro\">Read</a>"
      "<img src=\"/assets/images/photo.png\" alt='Photo'>"
      "<pre><code>&lt;a href=\"/articles/first\"&gt;{{data.name}}&lt;/a&gt;</code></pre>"
      "<!-- href=\"/not-an-export\" -->">>;
render(<<"/articles/first">>) -> <<"<h1 id='intro'>First</h1><a href=\"second\">Next</a>">>;
render(<<"/articles/second">>) -> <<"<h1>Second</h1><a href='/'>Home</a>">>;
render(<<"/assets/site.css">>) -> <<"body { background-image: url('images/photo.png'); }">>;
render(<<"/assets/images/photo.png">>) -> <<0, 1, 2, 255>>.

read(Directory, File) -> {ok, Body} = file:read_file(filename:join(Directory, File)), Body.
contains(Body, Text) -> ?assertNotEqual(nomatch, binary:match(Body, Text)).

with_directory(Fun) ->
    Directory = filename:join("_build", "static-test-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(filename:dirname(Directory), "placeholder")),
    try Fun(Directory) after file:del_dir_r(Directory) end.
