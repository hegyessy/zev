-module(zev_generators).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = [{"ZEV_DATABASE", false} | zev_tool_guide:fixture(Root, Work, "Generator Test")],
    Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
    Bundle = filename:join(Work, "installed"),
    run([zev_tool_registry:source(Root, Env, "scripts/package_cli.sh"), Bundle], Work, Env),
    small_site(Root, Work, Bundle, Env),
    run([filename:join(Bundle, "bin/zev"), "new", "generator_app"], Work, Env),
    App = filename:join(Work, "generator_app"), Cli = filename:join(App, "bin/zev"),
    false = filelib:is_file(filename:join(App, "src/generator_app_layout.erl")),
    Source = filename:join(App, "src/generator_app.erl"),
    InitialConfig = ~"config() ->\n    #{static => #{prefix => ~\"/assets/browser\"}, views => #{layout => ~\"layouts/site\"}}.",
    [_, DefaultConfig] = binary:split(zev_tool_files:read(filename:join(Root,
        "apps/zev_cli/priv/templates/app.erl.tpl")), ~"config() ->"),
    ConfigAnchor = binary:replace(<<"config() ->", DefaultConfig/binary>>,
        ~"@@APP@@", ~"generator_app", [global]),
    ok = zev_tool_files:replace(Source, string:trim(ConfigAnchor), InitialConfig),
    %% Keep an application-owned shell config separate from persistence setup.
    ok = zev_tool_files:replace(filename:join(App, "rebar.config"),
        ~"{shell, [{apps, [generator_app]}]}.",
        ~"{shell, [{apps, [generator_app]}, {config, \"config/development.config\"}]}."),
    ok = zev_tool_files:write(filename:join(App, "config/development.config"), ~"[].\n"),
    generate(Root, App, Cli, Env),
    development_release_config(App),
    run([Cli, "add", "channels"], App, Env),
    run([Cli, "g", "channel", "updates"], App, Env),
    run([Cli, "g", "api", "messages"], App, Env),
    second_resource(App, Cli, Env),
    grouped_resource(Root, App, Cli, Env),
    model_rules(App),
    false = filelib:is_file(filename:join(App, "test/generator_app_test_db.erl")),
    fixture_dependency(App, Version),
    %% Resource setup is emitted by the generator, including optional packages,
    %% browser settings and supervised SQLite. Build it unchanged.
    contains(zev_tool_files:read(Source), ~"static => #{prefix => ~\"/assets/browser\"}"),
    contains(zev_tool_files:read(Source), ~"views => #{layout => ~\"layouts/site\"}"),
    TestFixture = lists:last(guide(App)),
    run([Cli, "test"], App, Env),
    fixed_page_migration(Root, App),
    manual_fixed_page(App),
    rename_resource(App),
    page_behavior(Root, App),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    ok = zev_tool_files:write(filename:join(App, "test/generator_model_contract_tests.erl"),
        zev_tool_files:read(filename:join(Root, "scripts/fixtures/generator_model_contract_tests.erl"))),
    ok = zev_tool_files:write(filename:join(App, "test/generator_paths_contract_tests.erl"),
        zev_tool_files:read(filename:join(Root, "scripts/fixtures/generator_paths_contract_tests.erl"))),
    run([Cli, "test"], App, Env),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    false = filelib:is_dir(filename:join(App, "data")),
    ct:pal("Passed: installed/project generators, automatic optional-library setup, previews, "
        "collisions, broken-app generation, generated tests, isolated SQLite fixtures, "
        "two-resource socket-free journeys, model validation and revisions."),
    ok = zev_tool_files:write(filename:join(App, "test/generator_resource_fixture_tests.erl"),
        ["-module(generator_resource_fixture_tests).\n"
         "-include_lib(\"eunit/include/eunit.hrl\").\n\n", TestFixture]),
    run([Cli, "build"], App, Env),
    Packages = zev_tool_distribution:packages(),
    Expected = lists:usort(["generator_app" | lists:append([maps:get(Name, Packages) ||
        Name <- ["zev", "zev_cli", "zev_dev", "zev_sqlite", "zev_session", "zev_csrf", "zev_channels", "zev_websocket"]])]),
    zev_tool_distribution:closure(App, Expected),
    html_setup(Root, App, Cli, Env),
    zev_tool_distribution:closure(App, lists:usort(Expected ++ maps:get("zev_html", Packages))),
    contains(run([Cli, "db", "status", "--offline"], App, Env), ~"Pending changes"),
    false = filelib:is_dir(filename:join(App, "data")),
    run([Cli, "db", "setup", "--offline"], App, Env),
    contains(run([Cli, "db", "status", "--offline"], App, Env), ~"Schema is up to date"),
    run([Cli, "test"], App, Env),
    Port = zev_tool_http:free_port(),
    Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    %% An ordinary generated form follows the selected listener without a second setting.
    RuntimeEnv = [{"APP_ORIGIN", false} | Env],
    Client = zev_tool_http:open(zev_generators),
    Server = zev_tool_process:start([Cli, "server", "--port", integer_to_list(Port), "--no-reload"],
        #{cwd => App, env => RuntimeEnv, pty => true}),
    try
        zev_tool_process:until(Server, fun(_) ->
            binary:match(get(Client, Base, "/people"), <<"Create a record">>) =/= nomatch end, 90000),
        zev_tool_process:output(Server, <<"Ze'ev app generator_app started\\.">>, 90000),
        Home = get(Client, Base, "/"),
        1 = length(binary:matches(Home, ~"<!doctype html>")),
        contains(Home, ~"<title>Welcome to generator_app</title>"),
        contains(Home, ~"<main><h1>Welcome to generator_app</h1>"),
        fixed_pages(Client, Base),
        Dynamic = get(Client, Base, "/about?title=About%20%3CZe%27ev%3E"),
        contains(Dynamic, ~"<title>About &lt;Ze&#39;ev&gt;</title>"),
        contains(Dynamic, ~"<main><h1>About &lt;Ze&#39;ev&gt;</h1>"),
        ScriptPage = get(Client, Base, "/interactive/example"),
        true = binary:match(ScriptPage,
            ~"<script type=\"module\" src=\"/assets/browser/pages/interactive/show.js\"></script>") =/= nomatch,
        true = binary:match(ScriptPage, ~"data-name=\"example\"") =/= nomatch,
        ScriptBody = get(Client, Base, "/assets/browser/pages/interactive/show.js"),
        true = binary:match(ScriptBody, ~"status.textContent") =/= nomatch,
        {404, _, _} = request(Client, get, {Base ++ "/static/pages/interactive/show.js", []}),
        nomatch = binary:match(get(Client, Base, "/about"), ~"/assets/browser/pages/interactive/show.js"),
        ct:pal("~ts", [zev_tool_browser:run(Root, "page_behavior_test.ts", ["-A"],
            Root, [{"ZEV_TEST_BASE", Base} | Env], 90000)]),
        ct:pal("~ts", [zev_tool_browser:run(Root, "form_casting_test.ts", ["-A"],
            Root, [{"ZEV_TEST_BASE", Base}, {"ZEV_TEST_RESOURCE_PATH", "/people"} | Env], 120000)]),
        {404, _, _} = request(Client, get, {Base ++ "/members", []}),
        {404, _, _} = request(Client, get, {Base ++ "/members/new", []}),
        development_browser(Root, Base, RuntimeEnv),
        forms(Client, Base),
        parcel_forms(Client, Base),
        book_forms(Client, Base),
        zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end,
    development_headless(Root, App, Cli, RuntimeEnv),
    explicit_origin(App, Cli, Env),
    origin_release(Root, App, Cli, Work, Env),
    ct:pal("Passed: emitted resource setup, grouped second resource, explicit actions at alternate URLs, "
        "guide fixture, renamed resource routes/links/forms/redirects, integer IDs, typed forms, "
        "escaped values, CSRF, missing records, retained validation/conflict input.")
end).

small_site(Root, Work, Bundle, Env) ->
    run([filename:join(Bundle, "bin/zev"), "new", "homepage", "--minimal"], Work, Env),
    App = filename:join(Work, "homepage"),
    Cli = filename:join(App, "bin/zev"),
    run([Cli, "test"], App, [{"FONTS_URL", false} | Env]),
    ok = zev_tool_guide:copy_samples(Root, App, [
        {"small_site_app", "src/homepage.erl"},
        {"small_site_layout", "priv/views/layouts/site.mustache"},
        {"small_site_home", "priv/views/home.mustache"},
        {"small_site_rsvp", "priv/views/rsvp.mustache"},
        {"small_site_jobs", "priv/work-history.json"}]),
    Css = ~"body { color: navy; }",
    ok = zev_tool_files:write(filename:join(App, "priv/public/styles.css"), Css),
    ok = zev_tool_files:write(filename:join(App, "priv/views/hello.mustache"),
        ~"<h1>Hello, {{params.name}}</h1>"),
    ok = zev_tool_files:replace(filename:join(App, "src/homepage.erl"), ~"    [\n",
        ["    [\n", zev_tool_guide:sample(Root, "small_site_greeting"), "\n", ~"""
                zev:post(~"/rsvp", fun(Ctx) ->
                    zev:render(Ctx, 422, ~"rsvp", #{title => ~"Check <name>"})
                end),

        """]),
    ok = zev_tool_files:write(filename:join(App, "test/optional_html_tests.erl"), ~"""
        -module(optional_html_tests).
        -include_lib("eunit/include/eunit.hrl").

        mustache_only_test() ->
            ?assertError({missing_optional_package, zev_html}, zev:fragment([])),
            ?assertError({missing_optional_package, zev_html}, zev:html(#{}, [])).
        """),
    %% The project generator can still extend the guide's hand-written routes.
    run([Cli, "g", "page", "notes", "--template-only"], App, Env),
    match = re:run(run([Cli, "routes"], App, Env), ~S|POST\s+/rsvp\b|, [{capture, none}]),
    run([Cli, "test"], App, [{"FONTS_URL", false} | Env]),
    Server = zev_tool_process:start([Cli, "server", "--no-shell", "--no-reload", "--port", "0"],
        #{cwd => App, env => [{"FONTS_URL", "https://example.test/fonts.css"} | Env]}),
    Client = zev_tool_http:open(zev_small_site),
    try
        Base = headless_base(Server),
        {200, _, Home} = request(Client, get, {Base ++ "/", []}),
        {200, _, Invite} = request(Client, get, {Base ++ "/rsvp", []}),
        contains(Home, ~"<title>Work history</title>"),
        contains(Home, ~"Designer &amp; Developer"),
        contains(Invite, ~"<title>Join us</title>"),
        {"/rsvp", Invalid} = submit(Client, Base, "/rsvp", #{}, 422),
        contains(Invalid, ~"<title>Check &lt;name&gt;</title>"),
        contains(Invalid, ~"<main><h1>Check &lt;name&gt;</h1>"),
        {200, _, Greeting} = request(Client, get, {Base ++ "/hello/Ada", []}),
        contains(Greeting, ~"<title>Welcome, Ada</title>"),
        contains(Greeting, ~"<h1>Hello, Ada</h1>"),
        [begin
            contains(Page, ~"href=\"/styles.css\""),
            contains(Page, ~"href=\"https://example.test/fonts.css\"")
        end || Page <- [Home, Invite]],
        {200, _, Css} = request(Client, get, {Base ++ "/styles.css", []}),
        {404, _, Missing} = request(Client, get, {Base ++ "/work-history.json", []}),
        contains(Missing, ~"Go back home"),
        contains(Missing, ~"href=\"/styles.css\"")
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

fixture_dependency(App, Version) ->
    zev_tool_distribution:requirements(App, Version, [zev, zev_sqlite]).

development_browser(Root, Base, Env) ->
    ct:pal("~ts", [zev_tool_browser:run(Root, "development_origin_test.ts", ["-A"],
        Root, [{"ZEV_TEST_BASE", Base} | Env], 90000)]).

headless_base(Server) ->
    #{output := Output} = zev_tool_process:output(Server, ~"press Ctrl-C to stop", 90000),
    {match, [Base]} = re:run(Output, ~B"ready at (http://127\.0\.0\.1:[0-9]+)",
        [{capture, [1], list}]),
    Base.

development_headless(Root, App, Cli, Env) ->
    Server = zev_tool_process:start([Cli, "server", "--no-shell", "--port", "0"],
        #{cwd => App, env => Env}),
    Client = zev_tool_http:open(zev_generator_headless),
    Template = filename:join(App, "priv/views/home.mustache"),
    Original = zev_tool_files:read(Template),
    Page = filename:join(App, "src/generator_app_home_page.erl"),
    OriginalPage = zev_tool_files:read(Page),
    try
        Base = headless_base(Server),
        development_browser(Root, Base, Env),
        ok = zev_tool_files:write(Template, [Original, "<p>Development origin reloaded</p>"]),
        zev_tool_process:until(Server, fun(_) -> binary:match(
            zev_tool_http:get(Client, Base ++ "/"), ~"Development origin reloaded") =/= nomatch end, 60000),
        development_browser(Root, Base, Env),
        ok = zev_tool_files:write(Page, binary:replace(OriginalPage,
            ~"Welcome to generator_app", ~"Development origin restarted", [global])),
        zev_tool_process:until(Server, fun(_) -> binary:match(
            zev_tool_http:get(Client, Base ++ "/"), ~"Development origin restarted") =/= nomatch end, 60000),
        %% Every browser journey starts a fresh session on the retained bound port.
        development_browser(Root, Base, Env),
        ok = zev_tool_process:signal(Server, sigint),
        #{status := 0} = zev_tool_process:until(Server, fun(#{status := S}) -> S =/= running end, 15000)
    after
        zev_tool_process:stop(Server), zev_tool_http:close(Client),
        ok = zev_tool_files:write(Template, Original),
        ok = zev_tool_files:write(Page, OriginalPage)
    end.

explicit_origin(App, Cli, Env) ->
    Port = zev_tool_http:free_port(), Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    %% An explicit external origin still governs CSRF when it differs from the listener.
    Origin = "http://localhost:" ++ integer_to_list(Port),
    Server = zev_tool_process:start([Cli, "server", "--no-shell", "--no-reload", "--port", integer_to_list(Port)],
        #{cwd => App, env => [{"APP_ORIGIN", Origin} | Env]}),
    Client = zev_tool_http:open(zev_generator_explicit),
    try
        zev_tool_process:until(Server, fun(_) -> binary:match(
            zev_tool_http:get(Client, Base ++ "/books/new"), ~"Create") =/= nomatch end, 90000),
        Values = (fields(get(Client, Base, "/books/new")))#{~"title" => ~"Explicit development origin"},
        {ok, {{_, 403, _}, _, _}} = zev_tool_http:post_form(Client, Base ++ "/books",
            maps:to_list(Values), [{"origin", Base}], [{timeout, 5000}]),
        {ok, {{_, 303, _}, _, _}} = zev_tool_http:post_form(Client, Base ++ "/books",
            maps:to_list(Values), [{"origin", Origin}], [{timeout, 5000}])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

development_release_config(App) ->
    {ok, Terms} = file:consult(filename:join(App, "rebar.config")),
    Shell = proplists:get_value(shell, Terms),
    Config = proplists:get_value(config, Shell),
    "config/development.config" = Config,
    {ok, [[]]} = file:consult(filename:join(App, Config)),
    false = filelib:is_file(filename:join(App, "config/sys.config")),
    false = filelib:is_file(filename:join(App, "config/release.config.example")),
    ok.

origin_release(Root, App, Cli, Work, Env) ->
    Rebar = zev_tool_files:read(filename:join(App, "rebar.config")),
    DevelopmentData = zev_tool_files:read(filename:join(App, "data/development.sqlite3")),
    <<"SQLite format 3", 0, _/binary>> = DevelopmentData,
    run([Cli, "release"], App, Env),
    %% Build exactly what optional resource setup emitted; no release wiring repair.
    Rebar = zev_tool_files:read(filename:join(App, "rebar.config")),
    Release = filename:join(Work, "origin release"),
    ok = file:rename(filename:join(App, "_build/prod/rel/generator_app"), Release),
    %% The packaged server must not find the source checkout or its launcher.
    Hidden = App ++ " hidden",
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = "http://127.0.0.1:" ++ integer_to_list(Port),
        Runtime = [{"PORT", integer_to_list(Port)}, {"APP_ORIGIN", false} | zev_tool_release:environment(Env)],
        Launcher = filename:join(Release, "bin/generator_app"),
        {Status, Failure} = zev_tool_process:run([Launcher, "foreground"],
            #{cwd => Release, env => Runtime}, 60000),
        true = is_integer(Status) andalso Status =/= 0,
        contains(Failure, ~"development_server_required"),
        false = filelib:is_dir(filename:join(Release, "data")),
        Data = filename:join(Work, "deployment data.sqlite3"),
        OfflineCli = filename:join(Work, "installed/bin/zev"),
        OfflineEnv = lists:keystore("ZEV_DATABASE", 1, Runtime, {"ZEV_DATABASE", Data}),
        deployment_setup(Root, OfflineCli, Launcher, Work, OfflineEnv),
        true = filelib:is_file(Data),
        DeploymentEnv = lists:keystore("APP_ORIGIN", 1, OfflineEnv, {"APP_ORIGIN", "https://example.test"}),
        Server = zev_tool_process:start([Launcher, "foreground"],
            #{cwd => Work, env => DeploymentEnv}),
        Client = zev_tool_http:open(zev_generator_release),
        try
            zev_tool_process:until(Server, fun(_) -> binary:match(
                zev_tool_http:get(Client, Base ++ "/books/new"), ~"Create") =/= nomatch end, 60000),
            ok = zev_tool_release:identity(Launcher, Work, DeploymentEnv, Server, "generator_app"),
            Data = zev_tool_release:call([Launcher, "eval", "maps:get(database, generator_app_db:options())."],
                Work, DeploymentEnv),
            nomatch = binary:match(get(Client, Base, "/books"), ~"Explicit development origin"),
            fixed_pages(Client, Base),
            contains(get(Client, Base, "/about?title=Packaged%20page"),
                ~"<main><h1>Packaged page</h1>"),
            {200, Headers, Form} = request(Client, get, {Base ++ "/books/new", []}),
            Cookies = [Cookie || {"set-cookie", Cookie} <- Headers],
            true = Cookies =/= [],
            [true = string:find(string:lowercase(Cookie), "; secure") =/= nomatch || Cookie <- Cookies],
            %% Model a TLS-terminating proxy carrying the secure cookie to the HTTP listener.
            CookieHeader = lists:flatten(lists:join("; ", [hd(string:split(Cookie, ";")) || Cookie <- Cookies])),
            Values = (fields(Form))#{~"title" => ~"Packaged HTTPS origin"},
            {ok, {{_, 403, _}, _, _}} = zev_tool_http:post_form(Client, Base ++ "/books",
                maps:to_list(Values), [{"cookie", CookieHeader}, {"origin", Base}], [{timeout, 5000}]),
            {ok, {{_, 303, _}, _, _}} = zev_tool_http:post_form(Client, Base ++ "/books",
                maps:to_list(Values), [{"cookie", CookieHeader}, {"origin", "https://example.test"}], [{timeout, 5000}]),
            contains(get(Client, Base, "/books"), ~"Packaged HTTPS origin"),
            ok = zev_tool_release:stop(Launcher, Work, DeploymentEnv, Server)
        after zev_tool_process:stop(Server), zev_tool_http:close(Client) end,
        release_restart(Launcher, Work, DeploymentEnv, Base, Data),
        false = filelib:is_dir(filename:join(Release, "data"))
    after ok = file:rename(Hidden, App) end,
    DevelopmentData = zev_tool_files:read(filename:join(App, "data/development.sqlite3")),
    ct:pal("Passed: generated release without repair, "
        "source-free relocated release, explicit offline deployment setup, stable identity/control, "
        "saved data after restart, and untouched development store.").

deployment_setup(Root, Cli, Launcher, Work, Env) ->
    ["export ZEV_DATABASE=/absolute/path/release-data.sqlite3" | Commands] =
        string:split(binary_to_list(string:trim(
            zev_tool_guide:sample(Root, "database_setup_deployment_offline"))), "\n", all),
    Substitutions = #{"zev" => Cli, "_build/prod/rel/your_app/bin/your_app" => Launcher},
    [begin
        Arguments = [maps:get(Word, Substitutions, Word) || Word <- string:lexemes(Command, " ")],
        Output = run(Arguments, Work, Env),
        contains(Output, ~"Schema is up to date")
    end || Command <- Commands],
    2 = length(Commands),
    ok.

release_restart(Launcher, Work, Env, Base, Data) ->
    Server = zev_tool_process:start([Launcher, "foreground"], #{cwd => Work, env => Env}),
    Client = zev_tool_http:open(zev_generator_release_restart),
    try
        zev_tool_process:until(Server, fun(_) -> binary:match(
            get(Client, Base, "/books"), ~"Packaged HTTPS origin") =/= nomatch end, 60000),
        ok = zev_tool_release:identity(Launcher, Work, Env, Server, "generator_app"),
        Data = zev_tool_release:call([Launcher, "eval", "maps:get(database, generator_app_db:options())."],
            Work, Env),
        ok = zev_tool_release:stop(Launcher, Work, Env, Server)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

html_setup(Root, App, Cli, Env) ->
    Before = snapshot(App),
    run([Cli, "add", "html", "--dry-run"], App, Env),
    Before = snapshot(App),
    run([Cli, "add", "html"], App, Env),
    Installed = snapshot(App),
    run([Cli, "add", "html"], App, Env),
    Installed = snapshot(App),
    %% Compile the actual guide component through the installed header/parse
    %% transform, then exercise its rendered UTF-8 and escaped text in zev test.
    ok = zev_tool_guide:copy_samples(Root, App,
        [{"html_components", "src/html_notes_components.erl"}]),
    ok = zev_tool_files:write(filename:join(App, "priv/views/card.mustache"), ~"{{data.card}}"),
    ok = zev_tool_files:write(filename:join(App, "test/generator_html_fixture_tests.erl"),
        ~"""
        -module(generator_html_fixture_tests).
        -export([routes/0]).
        -include_lib("eunit/include/eunit.hrl").

        routes() ->
            Tree = html_notes_components:card(#{title => ~"Zoë & 東京", body => ~"Plant <b>peas</b>."}),
            [zev:get(~"/tree", fun(Ctx) -> zev:html(Ctx, Tree) end),
             zev:get(~"/mixed", fun(Ctx) ->
                 zev:render(Ctx, ~"card", #{card => zev:fragment(Tree)})
             end)].

        guide_component_test() ->
            Config = zev:config(generator_app, #{port => 0, sessions => false}),
            App = zev:compile(?MODULE, maps:with([port, views, static], Config)),
            Card = ~"<article class=\"rounded border p-4\"><h3>Zoë &amp; 東京</h3><p>Plant &lt;b&gt;peas&lt;/b&gt;.</p></article>",
            lists:foreach(fun(Path) ->
                #{status := 200, body := Body} = zev_web:handle(App, zev_web:request(get, Path)),
                Html = iolist_to_binary(Body),
                ?assertEqual(1, length(binary:matches(Html, ~"<!doctype html>"))),
                ?assertNotEqual(nomatch, binary:match(Html, <<"<main>", Card/binary, "</main>">>))
            end, [~"/tree", ~"/mixed"]).

        """),
    run([Cli, "build"], App, Env).

generate(Root, App, Cli, Env) ->
    standalone_model(App, Cli, Env),
    run([Cli, "g", "template", "cards/member", "--dry-run"], App, Env),
    false = filelib:is_file(filename:join(App, "priv/views/cards/member.mustache")),
    run([Cli, "g", "template", "cards/member"], App, Env),
    run([Cli, "g", "route", "health", "--path", "/health"], filename:join(App, "src"), Env),
    [run([Cli, "g" | Args], App, Env) || Args <- [
        ["route", "submit_health", "--path", "/health", "--method", "POST"],
        ["route", "manual", "--path", "/manual", "--no-route"],
        ["page", "interactive/show", "--path", "/interactive/:id", "--script"]]],
    fixed_page_generation(Root, App, Cli, Env),
    Resource = [Cli, "g", "resource", "member", "name:text", "age:integer", "active:boolean",
        "note:nullable_text", "rank:nullable_integer", "verified:nullable_boolean", "--path", "/members",
        "--search", "name,note", "--display", "name", "--with-delete"],
    Unchanged = snapshot(App),
    run(Resource ++ ["--dry-run"], App, Env),
    Unchanged = snapshot(App),
    false = filelib:is_file(filename:join(App, "src/generator_app_member.erl")),
    run(Resource, App, Env),
    Installed = snapshot(App),
    [run([Cli, "add", Feature], App, Env) || Feature <- ["sessions", "data"]],
    Installed = snapshot(App),
    Before = zev_tool_files:read(filename:join(App, "src/generator_app.erl")),
    run([Cli, "g", "resource", "duplicate", "name:text", "--path", "/members"], App, Env, 1),
    Before = zev_tool_files:read(filename:join(App, "src/generator_app.erl")),
    false = filelib:is_file(filename:join(App, "src/generator_app_duplicate.erl")),
    Broken = filename:join(App, "src/broken.erl"),
    ok = zev_tool_files:write(Broken, <<"not Erlang\n">>),
    run([Cli, "g", "template", "cards/another"], App, Env),
    ok = file:delete(Broken).

fixed_page_generation(Root, App, Cli, Env) ->
    ["bin/zev" | Arguments] = string:lexemes(binary_to_list(string:trim(
        zev_tool_guide:sample(Root, "fixed_page_generate"))), " "),
    Command = [Cli | Arguments],
    Before = snapshot(App),
    run(Command ++ ["--dry-run"], App, Env),
    Before = snapshot(App),
    run(Command, App, Env),
    [run([Cli, "generate", "page", Name, "--template-only", "--path", Path | Options],
        App, Env) || {Name, Path, Options} <- [
        {"pages/about", "/company", []},
        {"pages/manual", "/manual-page", ["--no-route"]}]],
    [begin
        false = filelib:is_file(filename:join(App, "src/generator_app_" ++ Module ++ "_page.erl")),
        true = filelib:is_file(filename:join(App, "priv/views/" ++ Template ++ ".mustache")),
        true = filelib:is_file(filename:join(App, "test/generator_app_" ++ Module ++ "_page_tests.erl"))
    end || {Module, Template} <- [{"about", "about"}, {"pages_about", "pages/about"},
        {"pages_manual", "pages/manual"}]],
    Source = zev_tool_files:read(filename:join(App, "src/generator_app.erl")),
    contains(Source, string:trim(zev_tool_guide:sample(Root, "fixed_page_route"))),
    contains(Source, ~"zev_view:page(<<\"pages/about\">>, #{data => #{title => <<\"pages/about\">>}})"),
    nomatch = binary:match(Source, ~"/manual-page"),
    Installed = snapshot(App),
    run(Command, App, Env, 1),
    run([Cli, "g", "page", "duplicate_fixed", "--template-only", "--path", "/company"], App, Env, 1),
    run([Cli, "g", "page", "unsupported_fixed", "--template-only", "--script"], App, Env, 1),
    Installed = snapshot(App),
    %% The generated manual-route test is itself a small public-API consumer.
    %% Check its rendering configuration before registering the real app route.
    ok = zev_tool_files:write(filename:join(App, "test/generator_fixed_pages_tests.erl"), ~"""
        -module(generator_fixed_pages_tests).
        -include_lib("eunit/include/eunit.hrl").

        manual_render_test() ->
            App = zev:compile(generator_app_pages_manual_page_tests, #{port => 0, sessions => false}),
            Response = zev_web:handle(App, zev_web:request(get, ~"/manual-page")),
            ?assertMatch(#{status := 200}, Response),
            Body = iolist_to_binary(maps:get(body, Response)),
            ?assertEqual(1, length(binary:matches(Body, ~"<!doctype html>"))),
            ?assertNotEqual(nomatch, binary:match(Body, ~"<title>pages/manual</title>")),
            ?assertNotEqual(nomatch, binary:match(Body, ~"<main><h1>pages/manual</h1>")),
            ?assertNotEqual(nomatch, binary:match(Body, ~"href=\"/assets/browser/site.css\"")),
            Asset = zev_web:handle(App, zev_web:request(get, ~"/assets/browser/site.css")),
            ?assertMatch(#{status := 200}, Asset).
        """),
    ct:pal("Passed: fixed-page previews, nested templates, absent source modules, collision and script refusal atomicity.").

fixed_page_migration(Root, App) ->
    Template = filename:join(App, "priv/views/about.mustache"),
    Layout = filename:join(App, "priv/views/layouts/site.mustache"),
    TemplateBefore = zev_tool_files:read(Template),
    LayoutBefore = zev_tool_files:read(Layout),
    ok = zev_tool_guide:copy_samples(Root, App,
        [{"fixed_page_dynamic", "src/fieldnotes_about_page.erl"}]),
    ok = zev_tool_files:replace(filename:join(App, "src/generator_app.erl"),
        ~"zev_view:page(<<\"about\">>, #{data => #{title => <<\"about\">>}})",
        ~"zev_view:page(fieldnotes_about_page)"),
    TemplateBefore = zev_tool_files:read(Template),
    LayoutBefore = zev_tool_files:read(Layout),
    %% The app's route edit can share its timestamp with the preceding build.
    [ok = file:delete(Beam) || Beam <- filelib:wildcard(filename:join(
        [App, "_build", "*", "lib", "generator_app", "ebin", "generator_app.beam"]))],
    ok.

manual_fixed_page(App) ->
    ok = zev_tool_files:replace(filename:join(App, "src/generator_app.erl"),
        ~"additional_routes() ->",
        ~"""
        additional_routes() ->
            [{get, ~"/manual-page", zev_view:page(~"pages/manual", #{data => #{title => ~"pages/manual"}})}
                | manually_registered_routes()].

        manually_registered_routes() ->
        """).

fixed_pages(Client, Base) ->
    [begin
        Body = get(Client, Base, Path),
        1 = length(binary:matches(Body, ~"<!doctype html>")),
        contains(Body, iolist_to_binary(["<title>", Title, "</title>"])),
        contains(Body, iolist_to_binary(["<main><h1>", Title, "</h1>"])),
        contains(Body, ~"href=\"/assets/browser/site.css\"")
    end || {Path, Title} <- [{"/company", "pages/about"}, {"/manual-page", "pages/manual"}]],
    ok.

standalone_model(App, Cli, Env) ->
    Source = zev_tool_files:read(filename:join(App, "src/generator_app.erl")),
    Runtime = file:read_file(filename:join(App, "config/sys.config")),
    Ignore = zev_tool_files:read(filename:join(App, ".gitignore")),
    {ok, BeforeConfig} = file:consult(filename:join(App, "rebar.config")),
    AppFile = filename:join(App, "src/generator_app.app.src"),
    {ok, [{application, generator_app, BeforeApp}]} = file:consult(AppFile),
    Command = [Cli, "g", "model", "team", "title:text", "size:integer", "public:nullable_boolean"],
    Before = snapshot(App),
    run(Command ++ ["--dry-run"], App, Env),
    Before = snapshot(App),
    run(Command, App, Env),
    {ok, AfterConfig} = file:consult(filename:join(App, "rebar.config")),
    {ok, [{application, generator_app, AfterApp}]} = file:consult(AppFile),
    %% A plain model adds only its pure data dependency, not an adapter,
    %% sessions, a maintenance callback, or database/runtime configuration.
    [Added] = proplists:get_value(deps, AfterConfig) -- proplists:get_value(deps, BeforeConfig),
    zev_store = element(1, Added),
    [] = proplists:get_value(deps, BeforeConfig) -- proplists:get_value(deps, AfterConfig),
    true = proplists:delete(deps, BeforeConfig) =:= proplists:delete(deps, AfterConfig),
    [zev_store] = proplists:get_value(applications, AfterApp) -- proplists:get_value(applications, BeforeApp),
    [] = proplists:get_value(applications, BeforeApp) -- proplists:get_value(applications, AfterApp),
    true = proplists:delete(applications, BeforeApp) =:= proplists:delete(applications, AfterApp),
    Source = zev_tool_files:read(filename:join(App, "src/generator_app.erl")),
    Runtime = file:read_file(filename:join(App, "config/sys.config")),
    Ignore = zev_tool_files:read(filename:join(App, ".gitignore")),
    false = filelib:is_file(filename:join(App, "src/generator_app_db.erl")),
    run([Cli, "test"], App, Env),
    ct:pal("Passed: fresh model preview, pure data dependency setup, and generated validation tests before resource setup.").

second_resource(App, Cli, Env) ->
    Source = filename:join(App, "src/generator_app.erl"),
    %% This application gate must protect both the original and added resource.
    ok = zev_tool_files:replace(Source,
        ~"[zev:browser(), fun generator_app_db:assign/2]",
        ~"[zev:browser(), fun generator_app_access:require/2, fun generator_app_db:assign/2]"),
    ok = zev_tool_files:write(filename:join(App, "src/generator_app_access.erl"), ~"""
        -module(generator_app_access).
        -export([require/2]).

        require(#{request := #{headers := Headers}} = Ctx, Next) ->
            case maps:get(~"x-generator-denied", Headers, ~"false") of
                ~"true" -> zev_http:text(403, ~"Application access denied");
                _ -> Next(Ctx)
            end.
        """),
    Paths = filename:join(App, "src/generator_app_member_paths.erl"),
    Authored = [zev_tool_files:read(Paths),
        "\n%% Application-owned path choices stay intact when another resource is added.\n"],
    ok = zev_tool_files:write(Paths, Authored),
    Before = zev_tool_files:read(Paths),
    Model = zev_tool_files:read(filename:join(App, "src/generator_app_member.erl")),
    Page = zev_tool_files:read(filename:join(App, "src/generator_app_member_page.erl")),
    Database = filename:join(App, "src/generator_app_db.erl"),
    ok = zev_tool_files:replace(Database, ~"models() -> [",
        ~"models() -> [\n        %% Keep the first schema and this application comment.\n        "),
    ExistingDatabase = zev_tool_files:read(Database),
    Command = [Cli, "g", "resource", "parcel", "label:text", "weight:integer", "--path", "/parcels"],
    Preview = snapshot(App),
    run(Command ++ ["--dry-run"], App, Env),
    Preview = snapshot(App),
    false = filelib:is_file(filename:join(App, "src/generator_app_parcel.erl")),
    run(Command, App, Env),
    Before = zev_tool_files:read(Paths),
    Model = zev_tool_files:read(filename:join(App, "src/generator_app_member.erl")),
    Page = zev_tool_files:read(filename:join(App, "src/generator_app_member_page.erl")),
    true = filelib:is_file(filename:join(App, "src/generator_app_parcel_paths.erl")),
    [Prefix, Suffix] = binary:split(ExistingDatabase, ~"models() -> ["),
    [Prefix, Added] = binary:split(zev_tool_files:read(Database), ~"models() -> ["),
    contains(Added, Suffix),
    contains(Added, ~"generator_app_parcel"),
    contains(zev_tool_files:read(Source),
        ~"generator_app_member_page:routes() ++ generator_app_parcel_page:routes()"),
    ok.

rename_resource(App) ->
    %% This single application-owned definition must move routes and every
    %% consumer together, including generated tests, links, forms and redirects.
    Paths = filename:join(App, "src/generator_app_member_paths.erl"),
    ok = zev_tool_files:replace(Paths, ~"/members", ~"/people"),
    %% The rename can share a filesystem timestamp with the preceding build.
    %% Discard both profiles' old output so the next check compiles the edit.
    [ok = file:delete(Beam) || Beam <- filelib:wildcard(filename:join(App,
        "_build/*/lib/generator_app/ebin/generator_app_member_paths.beam"))],
    ok.

grouped_resource(Root, App, Cli, Env) ->
    Source = filename:join(App, "src/generator_app.erl"),
    ok = zev_tool_files:replace(Source, ~"routes() ->", ~"""
        routes() ->
            generated_routes() ++ zev_web:group([zev:browser()], additional_routes()).

        additional_routes() -> [].

        generated_routes() ->
        """),
    Database = filename:join(App, "src/generator_app_db.erl"),
    %% A custom backend/schema expression remains application-owned.
    ok = zev_tool_files:replace(Database, ~"models() ->",
        ~"models() -> configured_models().\n\nconfigured_models() ->"),
    Before = snapshot(App),
    ExistingDatabase = zev_tool_files:read(Database),
    run([Cli, "g", "resource", "book", "title:text", "--path", "/books",
        "--no-route"], App, Env, 1),
    Before = snapshot(App),
    %% Opaque helper calls need manual registration even with an existing
    %% database. Neither a failed edit nor preview may create partial files.
    run([Cli, "g", "resource", "book", "title:text", "--path", "/books",
        "--manual-database"], App, Env, 1),
    Before = snapshot(App),
    false = filelib:is_file(filename:join(App, "src/generator_app_book.erl")),
    Commands = [string:lexemes(binary_to_list(Line), " ") || Line <- binary:split(
        string:trim(zev_tool_guide:sample(Root, "resource_second_generate")), ~"\n", [global])],
    [["bin/zev" | Preview], ["bin/zev" | Apply]] = Commands,
    run([Cli | Preview], App, Env),
    Before = snapshot(App),
    false = filelib:is_file(filename:join(App, "src/generator_app_book.erl")),
    run([Cli | Apply], App, Env),
    Generated = snapshot(App),
    ExistingDatabase = zev_tool_files:read(Database),
    %% Execute the same declarations and schema entry shown in the guide.
    Model = string:trim(fixture_sample(Root, "resource_second_schema")),
    ok = zev_tool_files:replace(Database, ~"configured_models() -> [", ["configured_models() -> [", Model, ", "]),
    Routes = string:trim(fixture_sample(Root, "resource_second_routes")),
    ok = zev_tool_files:replace(Source, ~"additional_routes() -> [].", [
        "additional_routes() ->\n    Store = [fun generator_app_db:assign/2],\n    [\n", Routes,
        ",\n{get, ~\"/enroll\", Store, zev_view:page(generator_app_member_page, new)},\n",
        "{post, ~\"/retire/people/:id\", Store, zev_view:page(generator_app_member_page, delete)}\n    ]."]),
    false = Before =:= Generated,
    ct:pal("Passed: grouped route edit refusal, canonical --no-route preview/apply, preserved backend, "
        "manual action declarations and schema mapping.").

model_rules(App) ->
    [begin
        Path = filename:join(App, "src/generator_app_" ++ Name ++ ".erl"),
        ok = zev_tool_files:replace(Path, ~"-export([schema/0]).", ~"-export([schema/0, validate/1])."),
        ok = file:write_file(Path, ["\n", Rule, "validate(_) -> #{}.\n"], [append])
    end || {Name, Rule} <- [
        {"member", "validate(#{name := <<>>}) -> #{name => required};\n"},
        {"parcel", "validate(#{weight := Weight}) when Weight < 0 -> #{weight => nonnegative};\n"}]],
    ok.

fixture_sample(Root, Name) ->
    binary:replace(zev_tool_guide:sample(Root, Name), ~"tasknotes", ~"generator_app", [global]).

%% Execute the exact page-behavior guide files after testing the unmodified
%% generated page. Only the route's module name changes for the canonical page.
page_behavior(Root, App) ->
    ok = zev_tool_guide:copy_samples(Root, App,
        [{"page_behavior_page", "src/fieldnotes_interactive_show_page.erl"},
         {"page_behavior_template", "priv/views/interactive/show.mustache"},
         {"page_behavior_script", "priv/static/pages/interactive/show.js"},
         {"page_behavior_helper", "priv/static/pages/interactive/greeting.js"},
         {"page_behavior_style", "priv/static/pages/interactive/show.css"}]),
    ok = zev_tool_files:replace(filename:join(App, "src/generator_app.erl"),
        ~"zev_view:page(generator_app_interactive_show_page)",
        ~"zev_view:page(fieldnotes_interactive_show_page)"),
    ok = file:delete(filename:join(App, "src/generator_app_interactive_show_page.erl")),
    %% The route edit may share its timestamp second with the preceding build.
    [ok = file:delete(Beam) || Beam <- filelib:wildcard(filename:join(
        [App, "_build", "*", "lib", "generator_app", "ebin", "generator_app.beam"]))],
    ok.

guide(App) ->
    {match, Blocks} = re:run(zev_tool_files:read(filename:join(App, "docs/generated/member.md")),
        <<"```erlang\n(.*?)```">>, [global, dotall, {capture, [1], binary}]),
    [Block || [Block] <- Blocks].

snapshot(App) ->
    %% Launcher bootstrap may create build/cache files during previews.
    Paths = ["rebar.config", ".gitignore", "src/generator_app.erl",
        "src/generator_app.app.src", "config/sys.config", "config/development.config",
        "config/release.config.example"],
    Files = lists:append([[filename:join(Directory, Name) || Name <-
        filelib:wildcard("**/*", filename:join(App, Directory)),
        filelib:is_regular(filename:join([App, Directory, Name]))] || Directory <-
        ["src", "priv/views", "test", "docs/generated"]]),
    [{Path, file:read_file(filename:join(App, Path))} || Path <- lists:usort(Paths ++ Files)].

forms(Client, Base) ->
    <<"Ready">> = get(Client, Base, "/health"),
    denied(Client, Base, "/people", "/people/new"),
    {404, _, _} = request(Client, get, {Base ++ "/people/missing", []}),
    %% An alternate URL still invokes the explicitly declared new action.
    {200, Headers, Page} = request(Client, get, {Base ++ "/enroll", []}),
    "no-store" = proplists:get_value("cache-control", Headers),
    #{~"active" := ~"false", ~"verified" := <<>>} = fields(Page),
    Values = #{<<"csrf">> => zev_tool_html:input(Page, <<"csrf">>), <<"name">> => <<"<b>Ada</b>">>,
        <<"age">> => <<"36">>, <<"active">> => <<"true">>, <<"note">> => <<>>,
        <<"rank">> => <<>>, <<"verified">> => <<>>},
    submit(Client, Base, "/people", Values#{<<"csrf">> => <<"wrong">>}, 403),
    {_, Required} = submit(Client, Base, "/people", Values#{~"name" => <<>>}, 422),
    <<>> = maps:get(~"name", fields(Required)),
    [begin
        {_, InvalidField} = submit(Client, Base, "/people", Values#{Field => <<"invalid">>}, 422),
        <<"invalid">> = maps:get(Field, fields(InvalidField)),
        contains(InvalidField, Message)
    end || {Field, Message} <- [{~"active", ~"active: Choose true or false."},
        {~"rank", ~"rank: Enter a whole number or leave blank."},
        {~"verified", ~"verified: Choose true, false, or unset."}]],
    {_, Invalid} = submit(Client, Base, "/people", Values#{<<"age">> => <<"abc">>}, 422),
    #{<<"age">> := <<"abc">>, <<"name">> := <<"<b>Ada</b>">>} = fields(Invalid),
    contains(Invalid, <<"&lt;b&gt;Ada&lt;/b&gt;">>),
    contains(Invalid, ~"age: Enter a whole number."),
    {_, Multiple} = submit(Client, Base, "/people", Values#{~"age" => ~"abc",
        ~"rank" => ~"bad", ~"active" => ~"invalid"}, 422),
    [contains(Multiple, Text) || Text <- [~"age: Enter a whole number.",
        ~"rank: Enter a whole number or leave blank.", ~"active: Choose true or false."]],
    {_, Raw} = submit(Client, Base, "/people", Values#{~"age" => ~"0036", ~"rank" => ~"-002",
        ~"active" => ~"<invalid>", ~"verified" => ~"false", ~"$unknown" => ~"ignored"}, 422),
    RawFields = fields(Raw),
    #{~"age" := ~"0036", ~"rank" := ~"-002", ~"active" := ~"<invalid>",
        ~"verified" := ~"false", ~"note" := <<>>} = RawFields,
    false = maps:is_key(~"$unknown", RawFields),
    contains(Raw, ~"Invalid value: &lt;invalid&gt;"),
    {Path, Body} = submit(Client, Base, "/people",
        Values#{~"age" => ~"0036", <<"unexpected">> => <<"ignored">>}, 200),
    match = re:run(Path, "^/people/[1-9][0-9]*$", [{capture, none}]),
    contains(Body, <<"&lt;b&gt;Ada&lt;/b&gt;">>), contains(Body, <<"<dd>36</dd>">>),
    contains(get(Client, Base, "/people"), list_to_binary(Path)),
    contains(get(Client, Base, "/people?q=Ada"), <<"&lt;b&gt;Ada&lt;/b&gt;">>),
    contains(get(Client, Base, "/people?q=nobody"), <<"No records yet.">>),
    EditPage = get(Client, Base, Path ++ "/edit"),
    %% Sharing the partial must preserve the actual rendered field structure.
    true = field_markup(Page) =:= field_markup(EditPage),
    Original = fields(EditPage),
    #{<<"note">> := <<>>, <<"rank">> := <<>>, <<"verified">> := <<>>} = Original,
    {_, Saved} = submit(Client, Base, Path, Original#{<<"name">> => <<"Saved">>,
        <<"note">> => <<"A note">>, <<"rank">> => <<"-2">>, <<"verified">> => <<"false">>}, 200),
    [contains(Saved, Text) || Text <- [<<"Saved">>, <<"<dd>-2</dd>">>, <<"<dd>false</dd>">>]],
    {_, Conflict} = submit(Client, Base, Path, Original#{<<"name">> => <<"My unsaved change">>,
        ~"age" => ~"00036", ~"rank" => ~"-002", ~"verified" => ~"true"}, 409),
    Revision = maps:get(<<"revision">>, Original),
    #{<<"revision">> := Revision, <<"name">> := <<"My unsaved change">>,
        ~"age" := ~"00036", ~"rank" := ~"-002", ~"verified" := ~"true", ~"note" := <<>>} = fields(Conflict),
    submit(Client, Base, Path, Original#{<<"revision">> => <<>>}, 422),
    submit(Client, Base, "/people/missing", Original, 404),
    delete(Client, Base, Path, Original#{<<"csrf">> => <<"wrong">>}, 403),
    delete(Client, Base, Path, Original, 409),
    Current = fields(get(Client, Base, Path)),
    %% A different URL still invokes delete rather than an inferred update.
    delete_at(Client, Base, "/retire" ++ Path, Current, 303),
    {404, _, _} = request(Client, get, {Base ++ Path, []}).

parcel_forms(Client, Base) ->
    denied(Client, Base, "/parcels", "/parcels/new"),
    New = get(Client, Base, "/parcels/new"),
    Values = (fields(New))#{~"label" => ~"<Fragile parcel>", ~"weight" => ~"12"},
    submit(Client, Base, "/parcels", Values#{~"csrf" => ~"wrong"}, 403),
    {_, Invalid} = submit(Client, Base, "/parcels", Values#{~"weight" => ~"twelve"}, 422),
    #{~"weight" := ~"twelve", ~"label" := ~"<Fragile parcel>"} = fields(Invalid),
    contains(Invalid, ~"weight: Enter a whole number."),
    {_, Negative} = submit(Client, Base, "/parcels", Values#{~"weight" => ~"-1"}, 422),
    ~"-1" = maps:get(~"weight", fields(Negative)),
    {Path, Created} = submit(Client, Base, "/parcels", Values, 200),
    contains(Created, ~"&lt;Fragile parcel&gt;"),
    contains(get(Client, Base, "/parcels"), list_to_binary(Path)),
    Edit = get(Client, Base, Path ++ "/edit"),
    true = field_markup(New) =:= field_markup(Edit),
    Original = fields(Edit),
    {Path, Saved} = submit(Client, Base, Path, Original#{~"weight" => ~"15"}, 200),
    contains(Saved, ~"<dd>15</dd>"),
    {_, Conflict} = submit(Client, Base, Path, Original#{~"label" => ~"Unsaved parcel",
        ~"weight" => ~"0013"}, 409),
    Revision = maps:get(~"revision", Original),
    #{~"revision" := Revision, ~"label" := ~"Unsaved parcel", ~"weight" := ~"0013"} = fields(Conflict),
    contains(get(Client, Base, Path), ~"<dd>15</dd>").

denied(Client, Base, Collection, New) ->
    Headers = [{"x-generator-denied", "true"}],
    {403, _, ~"Application access denied"} = request(Client, get, {Base ++ Collection, Headers}),
    Form = fields(get(Client, Base, New)),
    {ok, {{_, 403, _}, _, ~"Application access denied"}} = zev_tool_http:post_form(Client,
        Base ++ Collection, maps:to_list(Form), [{"origin", Base} | Headers], [{timeout, 5000}]).

field_markup(Html) ->
    {match, [Fields]} = re:run(Html, ~S/(<label>.*)<button type="submit">/,
        [dotall, {capture, [1], binary}]),
    WithValues = re:replace(Fields, ~S/value="[^"]*"/, ~"value=\"\"", [global, {return, binary}]),
    re:replace(WithValues, ~" selected", <<>>, [global, {return, binary}]).

book_forms(Client, Base) ->
    Form = fields(get(Client, Base, "/books/new")),
    {Path, Created} = submit(Client, Base, "/books", Form#{~"title" => ~"<A book>"}, 200),
    contains(Created, ~"&lt;A book&gt;"),
    contains(get(Client, Base, "/books"), list_to_binary(Path)),
    Edit = fields(get(Client, Base, Path ++ "/edit")),
    {Path, Saved} = submit(Client, Base, Path, Edit#{~"title" => ~"A second edition"}, 200),
    contains(Saved, ~"A second edition").

delete(Client, Base, Path, Values, Expected) ->
    delete_at(Client, Base, Path ++ "/delete", Values, Expected).

delete_at(Client, Base, Path, Values, Expected) ->
    {ok, {{_, Expected, _}, Headers, _}} = zev_tool_http:post_form(Client,
        Base ++ Path, maps:to_list(Values), [{"origin", Base}], [{timeout, 5000}]),
    case Expected of
        303 -> "/people" = proplists:get_value("location", Headers);
        _ -> ok
    end.

submit(Client, Base, Path, Values, Expected) ->
    {ok, {{_, Code, _}, FormHeaders, FormBody}} = zev_tool_http:post_form(Client,
        Base ++ Path, maps:to_list(Values), [{"origin", Base}], [{timeout, 5000}]),
    Response = {Code, FormHeaders, FormBody},
    case Response of
        {Status, Headers, _} when Status =:= 302; Status =:= 303 ->
            Location = proplists:get_value("location", Headers),
            [Collection | _] = string:lexemes(Path, "/"),
            match = re:run(Location, "^/" ++ Collection ++ "/[1-9][0-9]*$", [{capture, none}]),
            {Expected, _, Result} = request(Client, get, {Base ++ Location, []}),
            {Location, Result};
        {Expected, _, Result} -> {Path, Result};
        _ -> error({unexpected_form_response, Path, Expected, Response})
    end.

request(Client, Method, Request) ->
    {ok, {{_, Status, _}, Headers, Body}} = zev_tool_http:request(Client, Method, Request, [{timeout, 5000}]),
    {Status, Headers, Body}.
fields(Html) -> maps:from_list(zev_tool_html:fields(Html)).
get(Client, Base, Path) -> zev_tool_http:get(Client, Base ++ Path).
contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
run(Command, App, Env) -> run(Command, App, Env, 0).
run(Command, App, Env, Expected) ->
    ct:pal("Running ~tp in ~ts", [Command, App]),
    case zev_tool_process:run(Command, #{cwd => App, env => Env}, 180000) of
        {Expected, Output} -> ct:log("~ts", [Output]), Output;
        {Status, Output} -> error({command_failed, Command, Expected, Status, Output})
    end.
