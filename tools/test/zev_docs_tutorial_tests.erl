-module(zev_docs_tutorial_tests).
-include_lib("eunit/include/eunit.hrl").

worker_anchor_drift_test() -> temporary(fun(Root) ->
    App = filename:join(Root, "app"), Path = "src/fieldnotes.erl",
    write(Root, "docs/site/priv/docs/snippets/children.txt", <<"children() -> [].\n">>),
    [begin
        write(App, Path, Source),
        ?assertError({badmatch, _}, zev_docs_tutorial:prepare(Root, "worker", App)),
        ?assertEqual({ok, Source}, file:read_file(filename:join(App, Path)))
    end || Source <- [<<"-export([routes/0]).\n">>,
        <<"-export([routes/0, config/0]).\n-export([routes/0, config/0]).\n">>]]
end).

minimal_guide_requires_exactly_three_blocks_test() -> temporary(fun(Root) ->
    App = filename:join(Root, "app"),
    write(App, "src/garden.erl", ~"preserve existing app"),
    write(Root, "README.md", ~"""
        ```erlang
        app
        ```
        ```mustache
        home
        ```
        ```mustache
        hello
        ```
        ```erlang
        unexpected
        ```
        ## Try it

        """),
    ?assertError({badmatch, _}, zev_docs_tutorial:prepare(Root, "minimal", App)),
    ?assertEqual({ok, ~"preserve existing app"}, file:read_file(filename:join(App, "src/garden.erl")))
end).

malformed_svg_is_rejected_test() -> temporary(fun(Root) ->
    App = filename:join(Root, "app"),
    [write(App, Path, <<"existing">>) || Path <- ["priv/views/home.mustache", "priv/static/site.css"]],
    [write(Root, "docs/site/priv/docs/snippets/" ++ Name ++ ".txt", <<"sample">>) ||
        Name <- ["assets_markup", "assets_css", "assets_js"]],
    write(Root, "docs/site/priv/docs/snippets/assets_svg.txt", <<"<svg><rect></svg>">>),
    ?assertExit({fatal, _}, zev_docs_tutorial:prepare(Root, "assets", App)),
    ?assertNot(filelib:is_file(filename:join(App, "priv/static/images/notebook.svg")))
end).

temporary(Fun) ->
    Base = case os:getenv("TMPDIR") of false -> "/tmp"; Value -> Value end,
    Root = filename:join(Base, "zev tutorial test " ++ os:getpid() ++ " " ++
        integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Root),
    try Fun(Root) after ok = file:del_dir_r(Root) end.
write(Root, Path, Bytes) ->
    Target = filename:join(Root, Path),
    ok = filelib:ensure_dir(Target), ok = file:write_file(Target, Bytes).
