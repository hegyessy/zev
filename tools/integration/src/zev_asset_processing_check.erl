-module(zev_asset_processing_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Initial = zev_tool_guide:fixture(Root, Work, "Asset processing guide"),
    %% The displayed bare command must use this checkout's candidate CLI.
    InheritedPath = case os:getenv("PATH") of false -> "/usr/bin:/bin"; P -> P end,
    Env = [{"PATH", zev_tool_registry:source(Root, Initial, "bin") ++ ":" ++ InheritedPath} | Initial],
    shell_sample(Root, "create", Work, Env), App = filename:join(Work, "fieldnotes"),
    zev_tool_guide:copy_samples(Root, App, [
        {"asset_build_config", "deno.json"}, {"asset_build_script", "scripts/build-assets.js"},
        {"asset_build_css", "assets/cards.css"},
        {"asset_build_card_css", "assets/card.css"}, {"assets_svg", "priv/static/images/notebook.svg"}]),
    [begin Path = filename:join(App, Destination),
        ok = zev_tool_files:write(Path, [zev_tool_files:read(Path), "\n", zev_tool_guide:sample(Root, Sample)])
    end || {Sample, Destination} <- [{"asset_build_markup", "priv/views/home.mustache"}, {"asset_build_ignore", ".gitignore"}]],
    ok = zev_tool_files:replace(filename:join(App, "priv/views/layouts/site.mustache"), <<"</head>">>,
        [zev_tool_guide:sample(Root, "asset_build_link"), "</head>"]),
    ok = zev_tool_files:replace(filename:join(App, "rebar.config"),
        <<"{profiles, [{prod, [{erl_opts, [no_debug_info]}]}]}.">>, string:trim(zev_tool_guide:sample(Root, "asset_build_hook"))),
    shell_sample(Root, "asset_build_install", App, Env),
    Lock = zev_tool_files:read(filename:join(App, "deno.lock")),
    run(["deno", "task", "--frozen", "assets"], App, Env),
    Output = filename:join(App, "priv/static/built/cards.css"), First = digest(Output),
    true = byte_size(zev_tool_files:read(Output)) < lists:sum([byte_size(zev_tool_files:read(filename:join(App, "assets/" ++ Name))) ||
        Name <- ["cards.css", "card.css"]]),
    contains(zev_tool_files:read(Output), <<"../images/notebook.svg">>),
    Sentinel = filename:join(filename:dirname(Output), "keep.txt"), ok = zev_tool_files:write(Sentinel, <<"application-owned">>),
    ok = file:delete(Output),
    run(["deno", "run", "--config", "../deno.json", "--frozen", "--allow-read", "--allow-write=..",
        "--allow-env", "--allow-run", "../scripts/build-assets.js"], filename:join(App, "src"), Env), First = digest(Output),
    Lock = zev_tool_files:read(filename:join(App, "deno.lock")),
    [] = filelib:wildcard(filename:join(App, "node_modules")),
    <<"application-owned">> = zev_tool_files:read(Sentinel),
    Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_asset_processing),
    Server = zev_tool_process:start([filename:join(App, "bin/zev"), "server", "--port", integer_to_list(Port)],
        #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_guide:serving(Server, Client, Base, "/", <<"Weekend reading">>),
        zev_tool_process:output(Server, <<"Ze'ev dev: watching">>, 90000),
        zev_tool_process:output(Server, <<"Ze'ev app fieldnotes started\\.">>, 90000),
        ct:pal("~ts", [zev_tool_browser:run(Root, "asset_processing_test.ts", ["-A"], Root,
            [{"ZEV_TEST_APP", App}, {"ZEV_TEST_BASE", Base} | Env], 90000)]),
        zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end,
    ok = file:delete(Output), run(["bin/zev", "release"], App, Env), First = digest(Output),
    Released = filename:join(App, "_build/prod/rel/fieldnotes"),
    [Packaged] = filelib:wildcard(filename:join(Released, "lib/fieldnotes-*/priv/static/built/cards.css")),
    First = digest(Packaged), Card = filename:join(App, "assets/card.css"),
    ok = zev_tool_files:replace(Card, <<"#397362">>, <<"#6b3e75">>),
    run(["bin/zev", "release"], App, Env), Changed = digest(Output), true = Changed =/= First, Changed = digest(Packaged),
    EmptyCache = filename:join(Work, "empty-deno-cache"), ok = file:make_dir(EmptyCache),
    %% This is Deno CLI wording; revisit this assertion when upgrading Deno.
    failed_release(App, [{"DENO_DIR", EmptyCache}, {"NPM_CONFIG_REGISTRY", "http://127.0.0.1:9/"} | Env],
        Output, Packaged, Changed, <<"Failed caching npm package">>),
    Config = filename:join(App, "deno.json"), OriginalConfig = zev_tool_files:read(Config),
    try
        ok = zev_tool_files:replace(Config, <<"esbuild@0.28.2">>, <<"esbuild@0.28.1">>),
        failed_release(App, Env, Output, Packaged, Changed, <<"The lockfile is out of date">>),
        Lock = zev_tool_files:read(filename:join(App, "deno.lock"))
    after ok = zev_tool_files:write(Config, OriginalConfig) end,
    Entry = filename:join(App, "assets/cards.css"), Original = zev_tool_files:read(Entry),
    [begin ok = zev_tool_files:write(Entry, Bad), failed_release(App, Env, Output, Packaged, Changed, Message) end ||
        {Bad, Message} <- [{<<"@import \"./missing.css\";">>, <<"Asset build failed:">>},
            {<<".reading-card { color: red;">>, <<"assets/cards.css:1:">>},
            {<<"/* empty stylesheet */">>, <<"Asset build failed:">>}]],
    ok = zev_tool_files:write(Entry, Original),
    ok = zev_tool_files:replace(filename:join(App, "src/fieldnotes.erl"), <<"views =>">>,
        <<"static => #{prefix => <<\"/nested/assets\">>}, views =>">>),
    run(["bin/zev", "release"], App, Env), Release = filename:join(Work, "packaged"), ok = file:rename(Released, Release),
    relocated(Root, Release, Env, Output),
    <<"application-owned">> = zev_tool_files:read(Sentinel), [] = filelib:wildcard(filename:join(App, ".asset-build-*")),
    ct:pal("Passed: canonical recipe, identical clean/repeated builds, frozen lock and failure retention, owned output, nested prefix and relocated release.")
end).

failed_release(App, Env, Output, Packaged, Expected, Message) ->
    #{status := Status, output := Bytes} = zev_tool_process:capture(["bin/zev", "release"], #{cwd => App, env => Env}, 180000),
    true = Status =/= 0, contains(Bytes, Message), Expected = digest(Output), Expected = digest(Packaged).
relocated(Root, Release, Env, Output) ->
    Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_asset_recipe_release),
    Server = zev_tool_process:start([filename:join(Release, "bin/fieldnotes"), "foreground"],
        #{cwd => Release, env => [{"PORT", integer_to_list(Port)} | zev_tool_release:environment(Env)]}),
    try
        zev_tool_guide:serving(Server, Client, Base, "/", <<"Weekend reading">>),
        contains(zev_tool_http:get(Client, Base ++ "/"), <<"/nested/assets/built/cards.css">>),
        Css = zev_tool_files:read(Output), Css = zev_tool_http:get(Client, Base ++ "/nested/assets/built/cards.css"),
        Svg = zev_tool_guide:sample(Root, "assets_svg"), Svg = zev_tool_http:get(Client, Base ++ "/nested/assets/images/notebook.svg"),
        {ok, {{_, 404, _}, _, _}} = zev_tool_http:request(Client, get, {Base ++ "/assets/cards.css", []}, []),
        [] = filelib:wildcard(filename:join(Release, "**/node_modules"))
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.
shell_sample(Root, Name, Cwd, Env) -> run(["sh", "-eu", "-c", unicode:characters_to_list(zev_tool_guide:sample(Root, Name))], Cwd, Env).
digest(Path) -> crypto:hash(sha256, zev_tool_files:read(Path)).
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
