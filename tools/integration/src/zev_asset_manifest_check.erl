%% The displayed guide code is exercised in a disposable standalone app.
-module(zev_asset_manifest_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Asset manifest consumer"),
    Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
    Dependency = ["{zev_asset_manifest, \"~> ", Version, "\"}"],
    App = zev_tool_guide:generate(Root, Work, "manifest_consumer", Dependency,
        "[kernel, stdlib, zev, zev_asset_manifest]", Env),
    zev_tool_guide:copy_samples(Root, App, [
        {"asset_manifest_app", "src/manifest_consumer.erl"},
        {"asset_manifest_page", "src/manifest_consumer_home_page.erl"},
        {"asset_manifest_layout", "priv/views/layouts/site.mustache"},
        {"asset_manifest_home", "priv/views/home.mustache"}]),
    run(["bin/zev", "build"], App, Env),
    Packages = zev_tool_distribution:packages(),
    zev_tool_distribution:closure(App, lists:usort(["manifest_consumer", "zev_cli", "zev_dev" |
        maps:get("zev", Packages) ++ maps:get("zev_asset_manifest", Packages)])),
    generate_assets(App, Env),
    run(["bin/zev", "test"], App, Env),
    #{~"build" := Build} = json:decode(zev_tool_files:read(filename:join(App, "priv/asset-manifest.json"))),
    dev(App, Env, Build),
    run(["bin/zev", "release"], App, Env),
    release(App, Env, Build),
    ct:pal("Passed: displayed guide app builds independently, serves its verified asset alias, and packages that asset in a release.")
end).

generate_assets(App, Env) ->
    Expression = ~"""
        Js = <<"console.log('ready');", 10>>, Css = <<"body{color:#123}">>,
        Index = maps:from_list([{Name, #{sha256 => binary:encode_hex(crypto:hash(sha256, Body), lowercase),
            bytes => byte_size(Body)}} || {Name, Body} <- [{<<"app.js">>, Js}, {<<"app.css">>, Css}]]),
        M = zev_asset_manifest:create(#{<<"app_js">> => <<"app.js">>, <<"app_css">> => <<"app.css">>}, Index),
        Dir = filename:join(["priv", "static", binary_to_list(zev_asset_manifest:build(M))]),
        ok = filelib:ensure_dir(filename:join(Dir, "app.js")),
        ok = file:write_file(filename:join(Dir, "app.js"), Js),
        ok = file:write_file(filename:join(Dir, "app.css"), Css),
        ok = file:write_file("priv/asset-manifest.json", zev_asset_manifest:encode(M)), halt(0).
        """,
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, Env).

dev(App, Env, Build) ->
    Port = zev_tool_http:free_port(),
    serve(App, [filename:join(App, "bin/zev"), "server", "--port", integer_to_list(Port)],
        Env, Port, Build).

release(App, Env, Build) ->
    Port = zev_tool_http:free_port(),
    Launcher = filename:join(App, "_build/prod/rel/manifest_consumer/bin/manifest_consumer"),
    serve(App, [Launcher, "foreground"],
        [{"PORT", integer_to_list(Port)} | zev_tool_release:environment(Env)], Port, Build).

serve(App, Command, Env, Port, Build) ->
    Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    Client = zev_tool_http:open(zev_manifest_consumer),
    Server = zev_tool_process:start(Command, #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_guide:serving(Server, Client, Base, "/", ~"Welcome to manifest_consumer"),
        Html = zev_tool_http:get(Client, Base ++ "/"),
        Prefix = <<"/nested/assets/", Build/binary, "/">>,
        contains(Html, <<"<script type=\"module\" src=\"", Prefix/binary, "app.js\"></script>">>),
        contains(Html, <<"<link rel=\"stylesheet\" href=\"", Prefix/binary, "app.css\">">>),
        ~"console.log('ready');\n" = zev_tool_http:get(Client, Base ++ binary_to_list(<<Prefix/binary, "app.js">>))
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
