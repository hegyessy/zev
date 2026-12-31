-module(zev_assets_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Asset serving test"),
    run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", "asset_example"], Work, Env),
    App = filename:join(Work, "asset_example"),
    Robots = zev_tool_files:read(filename:join(Root, "docs/site/priv/docs/snippets/root_robots.txt")),
    ok = zev_tool_files:write(filename:join(App, "priv/public/robots.txt"), Robots),
    ok = zev_tool_files:write(filename:join(App, "priv/public/.well-known/security.txt"),
        ~"Contact: mailto:security@example.test\n"),
    ok = zev_tool_files:replace(filename:join(App, "src/asset_example.erl"), <<"views =>">>,
        <<"static => #{prefix => <<\"/assets\">>}, views =>">>),
    Css = filename:join(App, "priv/static/site.css"),
    ok = zev_tool_files:write(Css, [zev_tool_files:read(Css), "\n.asset-probe { color: rgb(10, 20, 30); }\n",
        binary:copy(<<"/* asset probe */\n">>, 100)]),
    ok = zev_tool_files:write(filename:join(App, "priv/static/site.js"),
        ["document.documentElement.dataset.assetRevision = 'first';\n", binary:copy(<<"// asset probe\n">>, 100)]),
    Home = filename:join(App, "priv/views/home.mustache"),
    ok = zev_tool_files:write(Home, [zev_tool_files:read(Home),
        "\n<p class=\"asset-probe\">Asset probe</p>\n<script src=\"{{assets.prefix}}/site.js\" defer></script>\n"]),
    Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_assets_check),
    Server = zev_tool_process:start([filename:join(App, "bin/zev"), "server", "--port", integer_to_list(Port)],
        #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_guide:serving(Server, Client, Base, "/", <<"Asset probe">>),
        zev_tool_process:output(Server, <<"Ze'ev dev: watching">>, 90000),
        zev_tool_process:output(Server, <<"Ze'ev app asset_example started\\.">>, 90000),
        root_files(Client, Base, Robots),
        ct:pal("~ts", [zev_tool_browser:run(Root, "assets_test.ts", ["-A"],
            Root, [{"ZEV_TEST_APP", App}, {"ZEV_TEST_BASE", Base} | Env], 90000)]),
        zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end,
    run(["bin/zev", "release"], App, Env),
    Release = filename:join(Work, "packaged"),
    ok = file:rename(filename:join(App, "_build/prod/rel/asset_example"), Release),
    ReleasedPort = zev_tool_http:free_port(), ReleasedBase = base(ReleasedPort),
    Probe = zev_tool_http:open(zev_assets_release),
    Runtime = zev_tool_process:start([filename:join(Release, "bin/asset_example"), "foreground"],
        #{cwd => Release, env => [{"PORT", integer_to_list(ReleasedPort)} | zev_tool_release:environment(Env)]}),
    try
        zev_tool_guide:serving(Runtime, Probe, ReleasedBase, "/", <<"Asset probe">>),
        root_files(Probe, ReleasedBase, Robots),
        {ok, {{_, 200, _}, CompressedHeaders, Compressed}} = wire(Probe, ReleasedBase, [{"accept-encoding", "gzip"}]),
        "gzip" = proplists:get_value("content-encoding", CompressedHeaders),
        Bytes = zev_tool_files:read(Css), Bytes = zlib:gunzip(Compressed),
        Etag = proplists:get_value("etag", CompressedHeaders), true = is_list(Etag),
        {ok, {{_, 304, _}, Repeated, <<>>}} = wire(Probe, ReleasedBase,
            [{"accept-encoding", "gzip"}, {"if-none-match", Etag}]),
        Etag = proplists:get_value("etag", Repeated),
        {ok, {{_, 200, _}, Identity, Bytes}} = wire(Probe, ReleasedBase, [{"accept-encoding", "identity"}]),
        IdentityEtag = proplists:get_value("etag", Identity), true = is_list(IdentityEtag), true = IdentityEtag =/= Etag,
        ct:pal("Passed: generated app and relocated release serve correct asset bytes, encodings and validators.")
    after zev_tool_process:stop(Runtime), zev_tool_http:close(Probe) end
end).
root_files(Client, Base, Robots) ->
    Request = fun(Method, Path, Headers) -> zev_tool_http:request(Client, Method,
        {Base ++ Path, Headers}, [{timeout, 5000}]) end,
    {ok, {{_, 200, _}, Headers, Robots}} = Request(get, "/robots.txt", []),
    Etag = proplists:get_value("etag", Headers), true = is_list(Etag),
    {ok, {{_, 304, _}, _, <<>>}} = Request(get, "/robots.txt", [{"if-none-match", Etag}]),
    {ok, {{_, 200, _}, Head, <<>>}} = Request(head, "/robots.txt", []),
    Etag = proplists:get_value("etag", Head),
    {ok, {{_, 200, _}, _, ~"Contact: mailto:security@example.test\n"}} =
        Request(get, "/.well-known/security.txt", []),
    ok.
wire(Client, Base, Headers) -> zev_tool_http:request(Client, get, {Base ++ "/assets/site.css", Headers}, [{timeout, 5000}]).
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
