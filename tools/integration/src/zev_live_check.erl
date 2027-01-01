%% The live component guide runs in independent consumers and a real release.
-module(zev_live_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    "28" = erlang:system_info(otp_release),
    lists:foreach(fun(Test) ->
        ct:pal("~ts", [zev_tool_browser:run(Root, Test, ["-A"], Root, [], 180000)])
    end, ["forms_client_test.ts", "live_morph_test.ts", "live_client_test.ts", "live_regions_test.ts"]),
    Env = zev_tool_guide:fixture(Root, Work, "Live component consumer"),
    Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
    Dependencies = zev_tool_guide:sample(Root, "live_install"),
    standalone(Root, Work, Dependencies, Version, Env),
    greeting(Root, Work, Version, Env),
    App = zev_tool_guide:generate(Root, Work, "live_members", Dependencies,
        "[kernel, stdlib, zev, zev_live, zev_html]", Env),
    zev_tool_guide:copy_samples(Root, App, [
        {"live_manifest", "src/live_members.app.src"},
        {"live_app", "src/live_members.erl"},
        {"live_editor", "src/live_members_editor.erl"},
        {"live_summary", "src/live_members_summary.erl"},
        {"live_layout", "src/live_members_layout.erl"},
        {"live_store", "src/live_members_store.erl"}]),
    ok = file:delete(filename:join(App, "test/live_members_home_page_tests.erl")),
    run(["bin/zev", "test"], App, Env),
    run(["bin/zev", "build"], App, Env),
    Packages = zev_tool_distribution:packages(),
    zev_tool_distribution:closure(App, lists:usort(["live_members", "zev_html", "zev_cli", "zev_dev" |
        maps:get("zev", Packages) ++ maps:get("zev_live", Packages)])),
    zev_tool_distribution:locked(App, Version),
    dev(Root, App, Work, Env),
    private_live(Root, App, Work, Env),
    run(["bin/zev", "release"], App, Env),
    relocated(Root, App, Work, Env),
    ct:pal("Passed: minimal standalone live library and exact dependency closure; canonical generated "
        "member editor; Chromium/WebKit draft, concurrent-save, validation, permission, crash and "
        "navigation checks; source-hidden relocated release browser checks on OTP 28.")
end).

%% The same component can fill a layout or sit below an existing heading.
greeting(Root, Work, Version, Env) ->
    Name = "live_greeting", App = filename:join(Work, Name),
    run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", Name], Work, Env),
    %% Add a component to the first-app tutorial, retaining its canonical test.
    run(["bin/zev", "generate", "page", "hello", "--path", "/hello/:name"], App, Env),
    [ok = zev_tool_files:write(filename:join(App, Path),
        binary:replace(zev_tool_guide:sample(Root, Sample),
            ~"fieldnotes", ~"live_greeting", [global])) || {Sample, Path} <- [
            {"hello_page", "src/live_greeting_hello_page.erl"},
            {"hello_template", "priv/views/hello.mustache"},
            {"test", "test/live_greeting_hello_page_tests.erl"}]],
    run(["bin/zev", "add", "sessions"], App, Env),
    Source = filename:join(App, "src/live_greeting.erl"),
    ok = zev_tool_files:replace(Source, ~"ip => Ip,", ~"ip => Ip, static => #{prefix => ~\"/assets\"},"),
    BeforeSession = greeting_session(Source),
    Layout = filename:join(App, "priv/views/layouts/site.mustache"),
    ok = zev_tool_files:replace(Layout, ~"</body>", ~"  <footer>Existing greeting site footer</footer>\n</body>"),
    BeforeLayout = zev_tool_files:read(Layout),
    BeforeAssets = zev_tool_files:read(filename:join(App, "priv/static/site.css")),
    Before = greeting_sources(App),
    run(["bin/zev", "add", "live", "--dry-run"], App, Env),
    Before = greeting_sources(App),
    run(["bin/zev", "add", "live"], App, Env),
    zev_tool_distribution:requirements(App, Version, [zev, zev_live]),
    Installed = greeting_sources(App),
    run(["bin/zev", "add", "live"], App, Env),
    Installed = greeting_sources(App),
    run(["bin/zev", "generate", "live", "greeting", "--path", "/greeting", "--dry-run"], App, Env),
    Installed = greeting_sources(App),
    run(["bin/zev", "generate", "live", "greeting", "--path", "/greeting"], App, Env),
    Generated = greeting_sources(App),
    {1, _} = zev_tool_process:run(["bin/zev", "generate", "live", "greeting", "--path", "/greeting"],
        #{cwd => App, env => Env}, 180000),
    Generated = greeting_sources(App),
    BeforeLayout = zev_tool_files:read(Layout),
    BeforeAssets = zev_tool_files:read(filename:join(App, "priv/static/site.css")),
    %% Compare the canonical concept module with the actual emitted module.
    Canonical = binary:replace(zev_tool_guide:sample(Root, "live_greeting"),
        ~"-module(fieldnotes_greeting_live).", ~"-module(live_greeting_greeting_live)."),
    Canonical = zev_tool_files:read(filename:join(App, "src/live_greeting_greeting_live.erl")),
    Template = zev_tool_guide:sample(Root, "live_component_template"),
    Template = zev_tool_files:read(filename:join(App, "priv/views/greeting.mustache")),
    %% A second component can be generated without registering a host.
    BeforeHost = zev_tool_files:read(Source),
    run(["bin/zev", "g", "live", "sidebar", "--dry-run"], App, Env),
    Generated = greeting_sources(App),
    run(["bin/zev", "g", "live", "sidebar"], App, Env),
    BeforeHost = zev_tool_files:read(Source),
    true = filelib:is_regular(filename:join(App, "src/live_greeting_sidebar_live.erl")),
    true = filelib:is_regular(filename:join(App, "test/live_greeting_sidebar_live_tests.erl")),
    false = filelib:is_regular(filename:join(App, "priv/views/sidebar.mustache")),
    %% Session policy added before live support must remain byte-for-byte intact.
    BeforeSession = greeting_session(Source),
    ok = zev_tool_files:write(filename:join(App, "priv/static/branded.css"), ~"""
        body {font-family: system-ui, sans-serif; margin: 0; max-width: none; padding: 0; background: #f4f5ed; color: #173a32;}
        header, footer {background: #173a32; color: white; padding: 1.5rem max(1.5rem, 50% - 21rem);}
        header a {color: white; font-weight: 700;}
        main {max-width: 42rem; margin: 3rem auto; padding: 0 1.5rem;}
        form {background: white; border: 1px solid #b9c8ad; border-radius: 1rem; padding: 2rem;}
        label {display: block; font-weight: 600; margin-bottom: .6rem;}
        input {font: inherit; width: 100%; box-sizing: border-box; padding: .7rem; border: 1px solid #789581; border-radius: .4rem;}
        form [role=status] {font-size: 1.5rem; margin-bottom: 0;}
        footer {margin-top: 3rem;}
        """),
    run(["bin/zev", "test"], App, Env),
    HelloPage = filename:join(App, "src/live_greeting_hello_page.erl"),
    Original = zev_tool_files:read(HelloPage),
    add_component(Root, App, Source),
    Original = zev_tool_files:read(HelloPage),
    run(["bin/zev", "test"], App, Env),
    run(["bin/zev", "build"], App, Env),
    zev_tool_distribution:locked(App, Version),
    greeting_docs(["erl"], zev_tool_guide:paths(App), App, Env),
    greeting_dev(Root, App, Env),
    run(["bin/zev", "release"], App, Env),
    greeting_release(Root, App, Work, Env),
    ct:pal("Passed: generated live setup preview/apply/idempotence, preserved sessions/assets/layout, "
        "one greeting by itself, beside existing content and twice on one URL in Chromium/WebKit and a relocated release.").

%% Apply the concept guide without touching the existing Hello page module.
%% Keep the generated greeting on its own URL for comparison.
add_component(Root, App, Source) ->
    Sample = fun(Name) -> binary:replace(zev_tool_guide:sample(Root, Name),
        ~"fieldnotes", ~"live_greeting", [global]) end,
    ok = zev_tool_files:replace(Source,
        ~"        {get, <<\"/hello/:name\">>, zev_view:page(live_greeting_hello_page)},\n", <<>>),
    %% Two instances of the unmodified generator output must also coexist.
    ok = zev_tool_files:replace(Source, ~"    ] ++ zev_live:components(",
        [~"    ] ++ ", string:trim(Sample("live_component_routes")),
            ~" ++ ", string:trim(Sample("live_twice_routes")),
            ~" ++ ", string:trim(Sample("live_search_routes")), ~" ++ zev_live:components("]),
    ok = zev_tool_files:write(filename:join(App, "src/live_greeting_search_live.erl"),
        Sample("live_search")),
    ok = zev_tool_files:write(filename:join(App, "priv/views/search.mustache"),
        Sample("live_component_template")),
    ok = zev_tool_files:write(filename:join(App, "priv/views/twice.mustache"),
        Sample("live_twice_template")),
    ok = file:write_file(filename:join(App, "priv/views/hello.mustache"),
        Sample("live_component_template"), [append]),
    ok = zev_tool_files:write(filename:join(App, "test/live_greeting_hello_page_tests.erl"),
        Sample("live_component_test")).

greeting_sources(App) ->
    Paths = [filename:join(App, "rebar.config")] ++ lists:append([
        filelib:wildcard(filename:join([App, Directory, "**/*"])) ||
        Directory <- ["src", "test", "priv", "config", "docs"]]),
    [{Path, zev_tool_files:read(Path)} || Path <- lists:sort(Paths), filelib:is_regular(Path)].

greeting_session(Source) ->
    {ok, Forms} = epp:parse_file(Source, [], []),
    [{function, _, config, 0, [{clause, _, [], [], Body}]}] =
        [F || {function, _, config, 0, _} = F <- Forms],
    {map, _, Fields} = lists:last(Body),
    [Session] = [Value || {map_field_assoc, _, {atom, _, sessions}, Value} <- Fields],
    erl_parse:map_anno(fun(_) -> 0 end, Session).

greeting_docs(Command, Paths, App, Env) ->
    Expression = ~"""
        lists:foreach(fun({Module, Kind, Name, Arity, Phrase}) ->
            {ok, {docs_v1, _, _, _, _, _, Entries}} = code:get_doc(Module),
            [#{~"en" := Text}] = [Doc || {{K, N, A}, _, _, Doc, _} <- Entries,
                K =:= Kind, N =:= Name, A =:= Arity],
            true = binary:match(Text, Phrase) =/= nomatch
        end, [{zev_live, function, component, 1, ~"single declared ID"},
              {zev_view, function, response, 2, ~"configured layout once"},
              {zev_mustache, function, render, 3, ~"{{{live}}}"},
              {zev_live, function, components, 2, ~"middleware"},
              {zev_live, function, components, 1, ~"{input, watch, Value}"},
              {zev_live, callback, outputs, 1, ~"current values"},
              {zev_live, function, component, 2, ~"ordinary response"},
              {zev_enhance, function, choice, 2, ~"data-zev-choices-for"},
              {zev_enhance, function, saved, 3, ~"303"},
              {zev_events, function, subscribe, 1, ~"zev_events_changed"},
              {zev_events, function, acknowledge, 1, ~"opaque signal"},
              {zev_web, type, route, 0, ~"middleware"},
              {zev_live, callback, handle_info, 2, ~"Omit this callback"}]),
        halt(0).
        """,
    run(Command ++ ["-noshell", "-pa" | Paths] ++ ["-eval", Expression], App, Env).

greeting_dev(Root, App, Env) ->
    Port = zev_tool_http:free_port(), Base = base(Port),
    Expression = ~"{ok, _} = application:ensure_all_started(live_greeting), receive stop -> halt(0) end.",
    Server = zev_tool_guide:runtime(App, Expression, [{"APP_ORIGIN", Base} | Env], Port),
    greeting_browser(Root, App, Server, Base, Env, true).

greeting_release(Root, App, Work, Env) ->
    Release = filename:join(Work, "relocated greeting release"),
    Hidden = filename:join(Work, "greeting-sources-hidden"),
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/live_greeting"), Release, fun(_) -> false end),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_dev-*")),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_live-*/src/*.erl")),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port),
        CleanEnv = lists:keystore("PATH", 1, zev_tool_release:environment(Env), {"PATH", "/usr/bin:/bin"}),
        Server = zev_tool_process:start([filename:join(Release, "bin/live_greeting"), "foreground"],
            #{cwd => Release, env => [{"PORT", integer_to_list(Port)}, {"APP_ORIGIN", Base} | CleanEnv]}),
        greeting_browser(Root, Release, Server, Base, Env, false)
    after ok = file:rename(Hidden, App) end.

greeting_browser(Root, App, Server, Base, Env, Visuals) ->
    Client = zev_tool_http:open(zev_live_greeting),
    VisualEnv = case Visuals of
        true -> case os:getenv("ZEV_LIVE_VISUALS") of
            false -> []; Directory -> [{"ZEV_LIVE_VISUALS", Directory}] end;
        false -> [{"ZEV_LIVE_VISUALS", false}]
    end,
    try
        zev_tool_guide:serving(Server, Client, Base, "/greeting", ~"Hello, stranger."),
        ct:pal("~ts", [zev_tool_browser:run(Root, "live_greeting_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base} | VisualEnv ++ Env], 180000)])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

standalone(Root, Work, Dependencies, Version, Env) ->
    {ok, Tokens, _} = erl_scan:string("[" ++ binary_to_list(Dependencies) ++ "]."),
    {ok, Entries} = erl_parse:parse_term(Tokens),
    Minimal = [zev_live],
    Pins = [Dependency || {Name, _} = Dependency <- Entries, lists:member(Name, Minimal)],
    Minimal = lists:sort([Name || {Name, _} <- Pins]),
    Consumer = filename:join(Work, "standalone"),
    Config = [io_lib:format("{minimum_otp_vsn, \"28\"}.~n{erl_opts, [warnings_as_errors]}.~n"
        "{deps, ~tp}.~n", [Pins]), zev_tool_registry:entry(Root, Env)],
    ok = zev_tool_files:write(filename:join(Consumer, "rebar.config"), Config),
    ok = zev_tool_files:write(filename:join(Consumer, "src/live_standalone.app.src"),
        ~"{application, live_standalone, [{vsn, \"0.1.0\"}, {applications, [kernel, stdlib, zev_live]}]}.\n"),
    %% The same route, process and access contracts must work with just the
    %% installed dependency and its transitive closure.
    [ok = zev_tool_files:copy(filename:join([Root, "apps/zev_live/test", File]),
        filename:join([Consumer, "test", File])) ||
        File <- ["zev_live_components_tests.erl", "zev_live_inputs_tests.erl", "zev_live_rows_tests.erl",
            "zev_live_read_only_fixture.erl", "zev_live_no_info_fixture.erl"]],
    run(["rebar3", "compile"], Consumer, Env),
    run(["rebar3", "eunit"], Consumer, Env),
    zev_tool_distribution:closure(Consumer, lists:sort(["live_standalone" |
        maps:get("zev_live", zev_tool_distribution:packages())])),
    zev_tool_distribution:locked(Consumer, Version),
    Expression = ~"""
        {ok, _} = application:ensure_all_started(live_standalone),
        {ok, [kernel, stdlib, crypto, cowlib, zev_web, zev_session, zev_csrf, zev_http, zev_channels]} =
            application:get_key(zev_live, applications),
        false = lists:keymember(zev_html, 1, application:which_applications()),
        false = lists:keymember(zev, 1, application:which_applications()),
        Client = zev_live:client(),
        #{status := 200, headers := Headers, body := Script} = Client(#{}),
        ~"text/javascript; charset=utf-8" = maps:get(~"content-type", Headers),
        true = byte_size(iolist_to_binary(Script)) > 1000,
        #{~"zev-forms.js" := FormScript} = zev_enhance:assets(),
        true = byte_size(FormScript) > 1000,
        #{type := ~"button", 'data-zev-choice' := ~"3"} = zev_enhance:choice(~"person", 3),
        halt(0).
        """,
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(Consumer)] ++
        ["-eval", Expression], Consumer, Env),
    ct:pal("Passed: independently consumed zev_live starts and serves its packaged client without zev or zev_html.").

dev(Root, App, Work, Env) ->
    Port = zev_tool_http:free_port(), Base = base(Port),
    Control = filename:join(Work, "live-control.json"),
    Driver = filename:join(Root, "scripts/fixtures/live_driver.erl"),
    Expression = io_lib:format(~"""
        {ok, live_driver} = compile:file(~tp, [{outdir, ~tp}, report, warnings_as_errors]),
        true = code:add_patha(~tp),
        {ok, _} = application:ensure_all_started(zev_live),
        {ok, _} = application:ensure_all_started(zev_html),
        {ok, _} = zev:start(live_members),
        true = is_pid(live_driver:start(~tp)),
        receive stop -> halt(0) end.
        """, [Driver, Work, Work, Control]),
    Server = zev_tool_guide:runtime(App, Expression, Env, Port),
    Client = zev_tool_http:open(zev_live_dev),
    try
        serving(Server, Client, Base),
        http(Client, Base),
        ct:pal("~ts", [zev_tool_browser:run(Root, "live_members_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_LIVE_CONTROL", Control} | Env], 240000)])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

%% Authenticated record isolation runs behind a disposable TLS edge. The fixture
%% and its filesystem controls never become generated-app/release files.
private_live(Root, App, Work, Env) ->
    Port = zev_tool_http:free_port(), EdgePort = zev_tool_http:free_port(),
    Control = filename:join(Work, "private-live-control.json"),
    Origin = "https://127.0.0.1:" ++ integer_to_list(EdgePort),
    Fixtures = [filename:join(Root, "scripts/fixtures/" ++ Name ++ ".erl") || Name <-
        ["private_live_fixture", "private_live_summary", "private_live_store"]],
    Expression = io_lib:format(~"""
        [begin {ok, _} = compile:file(File, [{outdir, ~tp}, report, warnings_as_errors]) end || File <- ~tp],
        true = code:add_patha(~tp),
        {ok, _} = application:ensure_all_started(zev_live),
        {ok, _} = application:ensure_all_started(zev_html),
        {ok, _} = zev:start(private_live_fixture),
        true = is_pid(private_live_fixture:driver(~tp)),
        receive stop -> halt(0) end.
        """, [Work, Fixtures, Work, Control]),
    PrivateEnv = [{"PRIVATE_LIVE_ORIGIN", Origin} | Env],
    Server = zev_tool_guide:runtime(App, Expression, PrivateEnv, Port),
    Client = zev_tool_http:open(zev_private_live),
    try
        zev_tool_guide:serving(Server, Client, base(Port), "/", ~"Username"),
        ct:pal("~ts", [zev_tool_browser:run(Root, "private_live_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Origin}, {"ZEV_PRIVATE_BACKEND", base(Port)},
             {"ZEV_PRIVATE_CONTROL", Control} | Env], 180000)]),
        #{output := Diagnostics} = zev_tool_process:snapshot(Server),
        [nomatch = binary:match(Diagnostics, Secret) || Secret <-
            [~"alice-test-password", ~"bob-test-password", ~"Alice secret", ~"Unsaved local draft"]]
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

relocated(Root, App, Work, Env) ->
    Release = filename:join(Work, "relocated release"),
    Hidden = filename:join(Work, "sources-hidden"),
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/live_members"),
        Release, fun(_) -> false end),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_dev-*")),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_live-*/src/*.erl")),
    [] = filelib:wildcard(filename:join(Release, "lib/*/ebin/live_driver.beam")),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port),
        Client = zev_tool_http:open(zev_live_release),
        CleanEnv = lists:keystore("PATH", 1, zev_tool_release:environment(Env),
            {"PATH", "/usr/bin:/bin"}),
        Server = zev_tool_process:start([filename:join(Release, "bin/live_members"), "foreground"],
            #{cwd => Release, env => [{"PORT", integer_to_list(Port)} | CleanEnv]}),
        try
            serving(Server, Client, Base),
            http(Client, Base),
            ct:pal("~ts", [zev_tool_browser:run(Root, "live_members_test.ts", ["-A"], Release,
                [{"ZEV_TEST_BASE", Base}, {"ZEV_LIVE_CONTROL", false} | Env], 180000)])
        after zev_tool_process:stop(Server), zev_tool_http:close(Client) end
    after ok = file:rename(Hidden, App) end.

http(Client, Base) ->
    {ok, {{_, 200, _}, Headers, _}} = zev_tool_http:request(Client, get, {Base ++ "/", []}, []),
    Csp = proplists:get_value("content-security-policy", Headers),
    true = is_list(Csp),
    true = string:find(Csp, "script-src 'self'") =/= nomatch,
    {ok, {{_, 403, _}, _, _}} = zev_tool_http:post_form(Client, Base ++ "/signin",
        [{"profile", "alice"}], [{"origin", Base}], []),
    {ok, {{_, 403, _}, _, _}} = zev_tool_http:request(Client, get, {Base ++ "/member", []}, []),
    {ok, {{_, 200, _}, ScriptHeaders, Script}} = zev_tool_http:request(Client, get,
        {Base ++ "/static/zev-live.js", []}, []),
    "text/javascript; charset=utf-8" = proplists:get_value("content-type", ScriptHeaders),
    true = byte_size(Script) > 1000,
    Asset = Base ++ "/static/zev-live.js",
    Etag = proplists:get_value("etag", ScriptHeaders),
    true = is_list(Etag),
    {ok, {{_, 200, _}, HeadHeaders, <<>>}} = zev_tool_http:request(Client, head, {Asset, []}, []),
    Etag = proplists:get_value("etag", HeadHeaders),
    {ok, {{_, 304, _}, _, <<>>}} = zev_tool_http:request(Client, get,
        {Asset, [{"if-none-match", Etag}]}, []),
    {ok, {{_, 200, _}, GzipHeaders, Gzip}} = zev_tool_http:request(Client, get,
        {Asset, [{"accept-encoding", "gzip"}]}, []),
    "gzip" = proplists:get_value("content-encoding", GzipHeaders),
    Script = zlib:gunzip(Gzip).

serving(Server, Client, Base) ->
    zev_tool_guide:serving(Server, Client, Base, "/", ~"Continue as Alice").
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
