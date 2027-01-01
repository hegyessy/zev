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

encoded_asset_test() ->
    with_directory(fun(Directory) ->
        Entries = [{page, ~"/"}, {asset, ~"/assets/icon@2x.png"}],
        Export = fun(Link) ->
            Render = fun
                (~"/") -> [~"<img src='", Link, ~"'>"];
                (~"/assets/icon@2x.png") -> <<1, 2, 3>>
            end,
            zev_static:export(Directory, Entries, Render, #{prefix => ~"/demo"})
        end,
        Export(~"/assets/icon%402x.png?v=2"),
        contains(read(Directory, "index.html"), ~"/demo/assets/icon%402x.png?v=2"),
        ?assertEqual(ok, zev_static:validate(Directory)),
        Twice = ~"/assets/icon%25402x.png",
        ?assertError({unexported_link, ~"/", Twice}, Export(Twice)),
        ?assertEqual(ok, zev_static:validate(Directory))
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

%% `mkdir public` followed by an export is a natural first attempt.
empty_directory_test() ->
    with_directory(fun(Directory) ->
        ok = file:make_dir(Directory),
        #{pages := [_, _, _]} = zev_static:export(Directory, entries(), fun render/1),
        ?assertEqual(ok, zev_static:validate(Directory)),
        ?assertEqual([], filelib:wildcard(filename:join(filename:dirname(Directory), ".zev-static-*")))
    end),
    %% Emptiness is settled when the directory is replaced: a file that arrives
    %% while pages render is not the exporter's to delete.
    with_directory(fun(Directory) ->
        ok = file:make_dir(Directory),
        ?assertError({cannot_replace_export, {error, _}},
            zev_static:export(Directory, [{page, ~"/"}], fun(_) ->
                ok = file:write_file(filename:join(Directory, "notes.txt"), ~"Mine"),
                ~"<p>Home</p>"
            end)),
        ?assertEqual({ok, ["notes.txt"]}, file:list_dir(Directory)),
        ?assertEqual(~"Mine", read(Directory, "notes.txt"))
    end).

%% The exporter replaces only what it wrote: anything else is refused by name,
%% and a manifest from another tool is never quoted in the error.
foreign_directory_test() ->
    Foreign = [{"keep.txt", ~"Keep me"},
        {"zev-static.json", ~"{\"name\":\"another tool\",\"token\":\"hunter2\"}"},
        {"zev-static.json", ~"not JSON"},
        {"zev-static.json", ~"{\"format\":\"zev-static-v2\",\"prefix\":\"/\",\"pages\":[],\"assets\":[]}"},
        {"nested/keep.txt", ~"Keep me"}],
    lists:foreach(fun({File, Body}) ->
        with_directory(fun(Directory) ->
            Path = filename:join(Directory, File),
            ok = filelib:ensure_dir(Path),
            ok = file:write_file(Path, Body),
            Absolute = filename:absname(Directory),
            ?assertError({not_a_previous_export, Absolute},
                zev_static:export(Directory, entries(), fun render/1)),
            ?assertEqual(Body, read(Directory, File)),
            ?assertNot(filelib:is_regular(filename:join(Directory, "index.html")))
        end)
    end, Foreign),
    with_directory(fun(Directory) ->
        ok = file:write_file(Directory, ~"A file, not a directory"),
        ?assertError({not_an_export_directory, _},
            zev_static:export(Directory, entries(), fun render/1)),
        ok = file:delete(Directory)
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
    ?assertError({duplicate_html_id, ~"x"},
        zev_static_html:inspect(~"<i id='y'></i><i id='x'></i><b id='x'></b><b id='y'></b>")).

script_text_test() ->
    Html = <<"<script src='/app.js'>const example = `<a href='/untouched'>`;</script>">>,
    ?assertEqual(#{ids => [], links => [<<"/app.js">>]}, zev_static_html:inspect(Html)),
    ?assertEqual(binary:replace(Html, <<"src='/app.js'">>, <<"src='/project/app.js'">>),
        zev_static_html:map_links(Html, fun(Value) -> <<"/project", Value/binary>> end)).

html_asset_test() ->
    with_directory(fun(Directory) ->
        Entries = [{page, ~"/"}, {asset, ~"/404.html"}, {asset, ~"/legacy/Old.HTM"},
            {asset, ~"/notes.txt"}],
        Render = fun(Broken) -> fun
            (~"/") -> ~"<h1 id='top'>Home</h1><a href='/legacy/Old.HTM#old'>Old</a>";
            (~"/404.html") -> <<"<p>Not found</p><a href='/#top'>Home</a>", Broken/binary>>;
            (~"/legacy/Old.HTM") -> ~"<h1 id='old'>Old</h1><a href='../404.html'>Lost</a>";
            (~"/notes.txt") -> ~"<a href='/missing'>Plain text, not a link</a>"
        end end,
        Options = #{prefix => ~"/project"},
        _ = zev_static:export(Directory, Entries, Render(<<>>), Options),
        contains(read(Directory, "404.html"), ~"<a href='/project/#top'>Home</a>"),
        contains(read(Directory, "legacy/Old.HTM"), ~"<a href='/project/404.html'>Lost</a>"),
        ?assertEqual(~"<a href='/missing'>Plain text, not a link</a>", read(Directory, "notes.txt")),
        ?assertEqual(ok, zev_static:validate(Directory)),
        Before = read(Directory, "404.html"),
        ?assertError({unexported_link, ~"/404.html", ~"/missing"},
            zev_static:export(Directory, Entries, Render(~"<a href=\"/missing\">Broken</a>"), Options)),
        ?assertEqual(Before, read(Directory, "404.html")),
        lists:foreach(fun({Html, Error}) ->
            ok = file:write_file(filename:join(Directory, "404.html"), Html),
            ?assertError({Error, ~"/project/404.html", _}, zev_static:validate(Directory))
        end, [{~"<a href='/missing'>Unprefixed</a>", missing_export_destination},
              {~"<a href='/project/legacy/Old.HTM#new'>Anchor</a>", missing_export_anchor}])
    end).

%% A self-contained error page keeps its styles; pages keep CSS in files.
html_asset_styles_test() ->
    with_directory(fun(Directory) ->
        Styled = ~"""
            <style>
              body > p { background: url(/not-checked.png) }
              p::after { content: "<a href='/not-a-link'>" }
            </style>
            <p style="color: red">Not found</p><a href="/">Home</a>
            """,
        Entries = [{page, ~"/"}, {asset, ~"/404.html"}],
        Render = fun(Home) -> fun(~"/") -> Home; (~"/404.html") -> Styled end end,
        _ = zev_static:export(Directory, Entries, Render(~"<p>Home</p>"), #{prefix => ~"/project"}),
        ?assertEqual(ok, zev_static:validate(Directory)),
        ?assertEqual(binary:replace(Styled, ~"href=\"/\"", ~"href=\"/project/\""),
            read(Directory, "404.html")),
        ?assertError({unsupported_export_element, ~"/", ~"<style>"},
            zev_static:export(Directory, Entries, Render(~"<style>p { color: red }</style>"))),
        ?assertError({unsupported_export_attribute, ~"/", ~"style"},
            zev_static:export(Directory, Entries, Render(~"<p style='color: red'>Home</p>"))),
        lists:foreach(fun({Html, Error}) ->
            ?assertError(Error, zev_static:export(Directory, Entries,
                fun(~"/") -> ~"<p>Home</p>"; (~"/404.html") -> Html end))
        end, [{~"<base href='/'>", {unsupported_export_element, ~"/404.html", ~"<base href='/'>"}},
              {~"<img srcset='a.png 2x'>", {unsupported_export_attribute, ~"/404.html", ~"srcset"}}])
    end).

%% On a large site, an error that names no page leaves the author to bisect.
validation_error_names_page_test() ->
    with_directory(fun(Directory) ->
        Entries = [{page, ~"/"}, {page, ~"/guides/setup"}, {asset, ~"/404.html"}],
        Render = fun(Source, Html) -> fun
            (Path) when Path =:= Source -> Html;
            (_) -> ~"<p id='main'>Fine</p>"
        end end,
        Options = #{prefix => ~"/project"},
        _ = zev_static:export(Directory, Entries, Render(none, <<>>), Options),
        Before = read(Directory, "guides/setup/index.html"),
        lists:foreach(fun({Source, File, Html, Error}) ->
            ?assertError(Error, zev_static:export(Directory, Entries, Render(Source, Html), Options)),
            ?assertEqual(Before, read(Directory, "guides/setup/index.html")),
            ok = file:write_file(filename:join(Directory, File), Html),
            ?assertError(Error, zev_static:validate(Directory)),
            _ = zev_static:export(Directory, Entries, Render(none, <<>>), Options)
        end, [{~"/guides/setup", "guides/setup/index.html",
                  ~"<h2 id='install'>One</h2><h2 id='use'>Use</h2><h2 id='install'>Two</h2>",
                  {duplicate_html_id, ~"/project/guides/setup/", ~"install"}},
              {~"/guides/setup", "guides/setup/index.html", ~"<style>p { color: red }</style>",
                  {unsupported_export_element, ~"/project/guides/setup/", ~"<style>"}},
              {~"/guides/setup", "guides/setup/index.html", ~"<img srcset='a.png 2x'>",
                  {unsupported_export_attribute, ~"/project/guides/setup/", ~"srcset"}},
              {~"/404.html", "404.html", ~"<p id='a'>One</p><p id='a'>Two</p>",
                  {duplicate_html_id, ~"/project/404.html", ~"a"}}])
    end).

%% Every malformed entry is refused before anything is rendered or written.
entry_shape_test() ->
    with_directory(fun(Directory) ->
        Export = fun(Entries) ->
            zev_static:export(Directory, Entries, fun(_) -> error(rendered) end)
        end,
        lists:foreach(fun({Kind, Path}) ->
            ?assertError({invalid_export_path, Path}, Export([{page, ~"/"}, {Kind, Path}]))
        end, [{page, ~"/about\n"}, {page, ~"/about/\n"}, {page, ~"\n"}, {page, <<>>},
              {asset, ~"/robots.txt\n"}, {asset, ~"/.well-known/security.txt\n"}, {asset, <<>>}]),
        lists:foreach(fun({Entry, Expected}) ->
            ?assertError({invalid_export_entry, 2, Expected}, Export([{page, ~"/"}, Entry]))
        end, [{{page, "/about"}, expected_binary_path},
              {{asset, 'robots.txt'}, expected_binary_path},
              {{page, [~"/about"]}, expected_binary_path},
              {{pages, ~"/about"}, expected_page_or_asset},
              {{~"page", ~"/about"}, expected_page_or_asset},
              {~"/about", expected_page_or_asset},
              {{page, ~"/about", #{}}, expected_page_or_asset}]),
        ?assertNot(filelib:is_dir(Directory))
    end).

letter_case_collision_test() ->
    with_directory(fun(Directory) ->
        Render = fun(Path) -> <<"<p>", Path/binary, "</p>">> end,
        lists:foreach(fun([{_, First}, {_, Second}] = Entries) ->
            ?assertError({export_path_case_collision, First, Second},
                zev_static:export(Directory, [{page, ~"/"} | Entries], Render))
        end, [[{page, ~"/About"}, {page, ~"/about"}],
              [{page, ~"/docs/API/"}, {page, ~"/docs/api"}],
              [{asset, ~"/Logo.PNG"}, {asset, ~"/logo.png"}],
              [{page, ~"/docs"}, {asset, ~"/Docs"}],
              [{page, ~"/one"}, {asset, ~"/ONE/index.html"}]]),
        ?assertNot(filelib:is_dir(Directory)),
        #{pages := [_, _]} = zev_static:export(Directory,
            [{page, ~"/About"}, {page, ~"/about-us"}], Render),
        ?assertEqual(ok, zev_static:validate(Directory))
    end).

%% One comment or inline script beyond what the regular-expression engine scans, about 10 MB.
oversized_markup_test_() ->
    {timeout, 60, fun() ->
        with_directory(fun(Directory) ->
            Comment = iolist_to_binary([~"<!--", binary:copy(~"x", 11_000_000),
                ~"--><a href=\"/missing\">Broken</a>"]),
            Script = binary:replace(binary:replace(Comment, ~"<!--", ~"<script>"), ~"-->", ~"</script>"),
            lists:foreach(fun(Html) ->
                ?assertError({export_scan_limit, ~"/big", match_limit},
                    zev_static:export(Directory, [{page, ~"/big"}], fun(_) -> Html end))
            end, [Comment, Script]),
            ?assertNot(filelib:is_dir(Directory)),
            _ = zev_static:export(Directory, [{page, ~"/big"}], fun(_) -> ~"<p>Small</p>" end,
                #{prefix => ~"/project"}),
            ok = file:write_file(filename:join(Directory, "big/index.html"), Comment),
            ?assertError({export_scan_limit, ~"/project/big/", match_limit},
                zev_static:validate(Directory))
        end)
    end}.

%% Browsers accept these addresses; uri_string:parse/1 rejects every one.
browser_accepted_link_test() ->
    with_directory(fun(Directory) ->
        External = [~"https://fonts.googleapis.com/css?family=Roboto|Open+Sans",
            ~"//fonts.googleapis.com/css?family=Roboto|Open+Sans",
            ~"https://example.com/search?q={query}",
            ~"https://example.com/café",
            ~"mailto:team@example.com?subject=Hello world"],
        Links = << <<"<a href=\"", Link/binary, "\">External</a>">> || Link <- External >>,
        Render = fun
            (~"/") -> <<"<link rel=\"stylesheet\" href=\"/site.css\"><h1 id=\"café\">Home</h1>"
                "<a href=\"#café\">Top</a><a href=\"/about?tags=a|b#über-uns\">About</a>"/utf8,
                Links/binary>>;
            (~"/about") -> ~"<h1 id=\"über-uns\">About</h1>";
            (~"/site.css") -> ~"a { background: url(\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'/>\"); }"
        end,
        lists:foreach(fun(Prefix) ->
            _ = zev_static:export(Directory, [{page, ~"/"}, {page, ~"/about"}, {asset, ~"/site.css"}],
                Render, #{prefix => Prefix}),
            Home = read(Directory, "index.html"),
            lists:foreach(fun(Link) -> contains(Home, <<"href=\"", Link/binary, "\"">>) end, External),
            contains(Home, ~"<a href=\"#café\">Top</a>"),
            contains(Home, <<"href=\"", Prefix/binary, "/about/?tags=a%7Cb#%C3%BCber-uns\"">>),
            ?assertEqual(ok, zev_static:validate(Directory))
        end, [<<>>, ~"/project"])
    end).

character_reference_test() ->
    ?assertEqual(#{ids => [<<"note-", 16#FFFD/utf8>>, <<16#FFFD/utf8>>, ~"é"], links => []},
        zev_static_html:inspect(~"<i id='&#233;'></i><i id='&#xD800;'></i><i id='note-&#1114112;'></i>")),
    with_directory(fun(Directory) ->
        Html = ~"<p id=\"note-&#x110000;\">Text</p><a href=\"#note-&#x110000;\">Note</a>",
        _ = zev_static:export(Directory, [{page, ~"/"}], fun(_) -> Html end),
        contains(read(Directory, "index.html"), ~"<p id=\"note-&#x110000;\">Text</p>"),
        ?assertEqual(ok, zev_static:validate(Directory))
    end).

unreadable_link_test() ->
    with_directory(fun(Directory) ->
        _ = zev_static:export(Directory, entries(), fun render/1),
        Before = read(Directory, "index.html"),
        Export = fun(Link) ->
            zev_static:export(Directory, [{page, ~"/"}], fun(_) ->
                <<"<link href=\"https://fonts.googleapis.com/css?family=Roboto|Open+Sans\">"
                    "<h1 id=\"top\">Home</h1><a href=\"", Link/binary, "\">Link</a>">>
            end)
        end,
        lists:foreach(fun(Link) ->
            ?assertError({unsupported_export_link, ~"/", Link}, Export(Link))
        end, [~"/#top#again", ~"12:30.html", ~"/#top%zz", ~"/#%E9", ~"/%zz", <<"/latin-", 233>>]),
        lists:foreach(fun(Link) ->
            ?assertError({unexported_link, ~"/", Link}, Export(Link))
        end, [~"/missing", ~"/my page", ~"/café", ~"missing?tags=a|b"]),
        %% A rewritten link is reported as published, with its space percent-encoded.
        lists:foreach(fun({Link, Published}) ->
            ?assertError({missing_export_anchor, ~"/", Published}, Export(Link))
        end, [{~"#missing", ~"#missing"}, {~"#café", ~"#café"}, {~"/#to p", ~"/#to%20p"}]),
        ?assertEqual(Before, read(Directory, "index.html")),
        ok = file:write_file(filename:join(Directory, "assets/site.css"),
            ~"body { background-image: url(images/%zz.png); }"),
        ?assertError({unsupported_export_link, ~"/assets/site.css", ~"images/%zz.png"},
            zev_static:validate(Directory))
    end).

%% A link resolves the same way when it is rewritten and when it is checked:
%% hosts serve /icon%402x.png and /icon@2x.png as the same file.
encoded_link_test() ->
    with_directory(fun(Directory) ->
        Entries = [{page, ~"/"}, {page, ~"/about"}, {asset, ~"/assets/icon@2x.png"}],
        Render = fun(Link) -> fun
            (~"/") -> <<"<a href=\"", Link/binary, "\">Link</a>">>;
            (~"/about") -> ~"<h1 id=\"to p\">About</h1><p id=\"café\">Staff</p><p id=\"100%\">All</p>";
            (~"/assets/icon@2x.png") -> <<0, 1, 2>>
        end end,
        lists:foreach(fun(Prefix) ->
            lists:foreach(fun({Link, Published}) ->
                _ = zev_static:export(Directory, Entries, Render(Link), #{prefix => Prefix}),
                contains(read(Directory, "index.html"),
                    <<"href=\"", Prefix/binary, Published/binary, "\"">>),
                ?assertEqual(ok, zev_static:validate(Directory))
            end, [{~"/assets/icon%402x.png", ~"/assets/icon%402x.png"},
                  {~"assets/%69con@2x.png?v=1", ~"/assets/icon%402x.png?v=1"},
                  {~"/%61bout#to%20p", ~"/about/#to%20p"},
                  {~"/about#caf%C3%A9", ~"/about/#caf%C3%A9"},
                  {~"/about#100%25", ~"/about/#100%25"}]),
            %% One decoding only: %2540 names a file called icon%402x.png.
            Unlisted = [~"/my%20page", ~"/caf%C3%A9", ~"/assets/icon%2540x.png", ~"/about%25"],
            lists:foreach(fun(Link) ->
                ?assertError({unexported_link, ~"/", Link},
                    zev_static:export(Directory, Entries, Render(Link), #{prefix => Prefix})),
                Written = <<Prefix/binary, Link/binary>>,
                Home = <<Prefix/binary, "/">>,
                ok = file:write_file(filename:join(Directory, "index.html"),
                    <<"<a href=\"", Written/binary, "\">Link</a>">>),
                ?assertError({missing_export_destination, Home, Written},
                    zev_static:validate(Directory))
            end, Unlisted)
        end, [<<>>, ~"/project"])
    end).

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

additional_url_attributes_test() ->
    with_directory(fun(Directory) ->
        Entries = [{page, ~"/"}, {asset, ~"/file"}],
        Markup = ~B|<button FORMACTION=/file>Go</button><q cite="/file"></q><use xlink:href="/file"/><OBJECT DATA="/file"></OBJECT><span data="/skip"></span>|,
        Render = fun(~"/") -> Markup; (~"/file") -> <<255>> end,
        zev_static:export(Directory, Entries, Render, #{prefix => ~"/site"}),
        Body = read(Directory, "index.html"),
        ?assertEqual(4, length(binary:matches(Body, ~"/site/file"))),
        ?assertNotEqual(nomatch, binary:match(Body, ~B|data="/skip"|)),
        ok = file:write_file(filename:join(Directory, "index.html"), ~B|<link imagesrcset="/file">|),
        ?assertError({unsupported_export_attribute, ~"/site/", ~"imagesrcset"}, zev_static:validate(Directory))
    end).
