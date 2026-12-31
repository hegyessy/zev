%% Export a real generated application, then serve only its relocated files.
-module(zev_static_export_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Static Export Test"),
    Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
    Cli = zev_tool_registry:source(Root, Env, "bin/zev"),
    run([Cli, "new", "fieldnotes"], Work, Env),
    App = filename:join(Work, "fieldnotes"),
    Home = filename:join(App, "priv/views/home.mustache"),
    ok = zev_tool_files:write(Home, [zev_tool_files:read(Home), ~"\n<p>Application-owned home.</p>\n"]),
    Owned = [{Name, zev_tool_files:read(filename:join(App, Name))} || Name <-
        ["priv/views/home.mustache", "priv/views/layouts/site.mustache", "priv/static/site.css"]],
    run([Cli, "generate", "blog", "posts", "--path", "/journal"], App, Env),
    [Bytes = zev_tool_files:read(filename:join(App, Name)) || {Name, Bytes} <- Owned],
    run(["bin/zev", "build"], App, Env),
    eval(App, Env, "non_existing = code:which(zev_static), "
        "try zev:export(fieldnotes, \"not-created\", #{pages => [~\"/\"]}) of "
        "_ -> error(expected_missing_optional_package) "
        "catch error:{missing_optional_package, zev_static} -> ok end, "
        "false = filelib:is_dir(\"not-created\"), halt(0)."),
    Before = zev_tool_files:read(filename:join(App, "rebar.config")),
    run([Cli, "add", "export", "--dry-run"], App, Env),
    Before = zev_tool_files:read(filename:join(App, "rebar.config")),
    run([Cli, "add", "export"], App, Env),
    Added = zev_tool_files:read(filename:join(App, "rebar.config")),
    run([Cli, "add", "export"], App, Env),
    Added = zev_tool_files:read(filename:join(App, "rebar.config")),
    zev_tool_distribution:requirements(App, Version,
        [zev, zev_cli, zev_dev, zev_content, zev_markdown, zev_frontmatter, zev_static]),
    fixture(App),
    run(["bin/zev", "build"], App, Env),
    standalone(App, Version, Env),
    %% Run the canonical guide call against the generated app without an adapter.
    Guide = zev_tool_guide:expression(Root, "static_export_app"),
    Expression = unicode:characters_to_list([
        "false = lists:keymember(fieldnotes, 1, application:which_applications()), "
        "#{format := ~\"zev-static-v1\"} = begin ", Guide,
        " end, ok = zev_static:validate(\"_build/public\"), "
        "false = lists:keymember(fieldnotes, 1, application:which_applications()), halt(0)."]),
    run(["rebar3", "shell", "--start-clean", "--eval", Expression], App, Env),
    eval(App, Env, "ok = export_probe:check(), halt(0)."),
    Published = filename:join(Work, "published"),
    ok = zev_tool_files:copy(filename:join(App, "exports/root"), Published),
    ok = zev_tool_files:copy(filename:join(App, "_build/public"), filename:join(Published, "fieldnotes")),
    %% Neither the app nor its dependency checkout remains at its build path.
    HiddenApp = filename:join(Work, "application-hidden"),
    Repository = zev_tool_registry:source(Root, Env, ""),
    HiddenRepository = filename:join(Work, "dependencies-hidden"),
    ok = file:rename(App, HiddenApp), ok = file:rename(Repository, HiddenRepository),
    try static_browser(Root, Published, Env)
    after ok = file:rename(HiddenApp, App), ok = file:rename(HiddenRepository, Repository) end,
    ct:pal("Passed: optional standalone export dependency and native Docs, generated blog at root/hosting prefix, "
        "selected pages/collection/assets, drafts, atomic failure preservation, and relocated static-only "
        "Chromium/WebKit desktop/narrow navigation.")
end).

fixture(App) ->
    Home = filename:join(App, "priv/views/home.mustache"),
    ok = zev_tool_files:write(Home, [zev_tool_files:read(Home), ~"""

    <p><a id="read-post" href="/journal/welcome/?from=home#start-with-one-idea">Read the welcome post</a></p>
    <p><a href="/robots.txt">Robots</a></p>
    <script src="/static/included.js" defer></script>
    """]),
    Directory = filename:join(App, "priv/content/posts"),
    ok = zev_tool_files:write(filename:join(Directory, "draft.md"),
        ~"---\ntitle: Hidden draft\ndraft: true\n---\n# Hidden draft\n"),
    ok = zev_tool_files:write(filename:join(Directory, "field-notes/photo.png"), image()),
    Feature = filename:join(Directory, "field-notes/index.md"),
    ok = zev_tool_files:write(Feature, [zev_tool_files:read(Feature), "\n![Local landscape](photo.png)\n"]),
    Css = filename:join(Directory, "field-notes/feature.css"),
    ok = zev_tool_files:write(Css, [zev_tool_files:read(Css),
        ~"\n.field-notes img { background-image: url(photo.png); }\n"]),
    ok = zev_tool_files:write(filename:join(App, "priv/public/robots.txt"), ~"User-agent: *\nDisallow:\n"),
    ok = zev_tool_files:write(filename:join(App, "priv/public/.well-known/security.txt"),
        ~"Contact: mailto:security@example.test\n"),
    %% Configure an included asset on the real generated app, not a rendering adapter.
    Source = filename:join(App, "src/fieldnotes.erl"),
    ok = zev_tool_files:replace(Source, ~"ip => Ip,", "ip => Ip, static => #{include => "
        "[fun() -> #{~\"included.js\" => ~\"document.documentElement.dataset.exportReady = 'yes';\"} end]},"),
    ok = zev_tool_files:replace(Source, ~"zev_view:page(fieldnotes_home_page)}",
        ~"zev_view:page(fieldnotes_home_page)},\n        {get, ~\"/unselected\", fun(_) -> zev_http:text(~\"Do not export me\") end}"),
    ok = zev_tool_files:write(filename:join(App, "src/export_probe.erl"), probe()),
    ok.

probe() -> ~"""
    -module(export_probe).
    -export([check/0, config/0, routes/0]).

    config() -> fieldnotes:config().
    routes() -> fieldnotes:routes() ++ [
        {get, ~"/redirect", fun(_) -> zev_http:redirect(302, ~"/") end},
        {get, ~"/unavailable", fun(_) -> zev_http:response(503, #{}, ~"Unavailable") end},
        {get, ~"/broken", fun(_) -> zev_http:html(~"<a href='/missing/'>Broken</a>") end}
    ].

    check() ->
        Root = "exports/root", Project = "_build/public",
        Options = #{pages => [~"/"], collections => [posts]},
        Manifest = zev:export(fieldnotes, Root, Options),
        ok = zev_static:validate(Root),
        [~"/", ~"/journal", ~"/journal/field-notes/", ~"/journal/welcome/"] =
            lists:sort([Path || #{source := Path} <- maps:get(pages, Manifest)]),
        AssetPaths = [Path || #{source := Path} <- maps:get(assets, Manifest)],
        [true = lists:member(Path, AssetPaths) || Path <- [~"/static/site.css", ~"/static/included.js",
            ~"/robots.txt", ~"/.well-known/security.txt", ~"/journal/field-notes/photo.png",
            ~"/journal/field-notes/feature.css"]],
        false = filelib:is_file(filename:join(Root, "journal/draft/index.html")),
        false = filelib:is_file(filename:join(Root, "unselected/index.html")),
        ok = zev_static:validate(Project),
        {ok, OriginalCss} = file:read_file("priv/content/posts/field-notes/feature.css"),
        {ok, OriginalCss} = file:read_file(filename:join(Project, "journal/field-notes/feature.css")),
        Before = files(Root),
        [begin
            Expected = {export_response, Path, {status, Status}},
            failed(fun() -> zev:export(?MODULE, Root, #{pages => [Path]}) end, Expected),
            Before = files(Root)
        end || {Path, Status} <- [{~"/missing", 404}, {~"/redirect", 302},
            {~"/unavailable", 503}, {~"/journal/draft/", 404}]],
        failed(fun() -> zev:export(?MODULE, Root, #{pages => [~"/broken"]}) end,
            {unexported_link, ~"/broken", ~"/missing/"}),
        Before = files(Root),
        failed(fun() -> zev:export(fieldnotes, Root, Options#{collections => [unknown]}) end),
        Before = files(Root),
        %% Concrete ASCII source paths remain the existing low-level boundary.
        failed(fun() -> zev:export(fieldnotes, Root, #{pages => [~"/caf%C3%A9/"]}) end,
            {invalid_export_path, ~"/caf%C3%A9/"}),
        Before = files(Root),
        %% CSS URLs are checked verbatim, not rewritten for the hosting prefix.
        CssPath = "priv/content/posts/field-notes/feature.css",
        PreviousProject = files(Project),
        ok = file:write_file(CssPath, [OriginalCss, ~"\nbody { background-image: url(/journal/field-notes/photo.png); }\n"]),
        try
            failed(fun() -> zev:export(fieldnotes, Project, Options#{prefix => ~"/fieldnotes"}) end,
                {missing_export_destination, ~"/fieldnotes/journal/field-notes/feature.css",
                    ~"/journal/field-notes/photo.png"}),
            PreviousProject = files(Project)
        after ok = file:write_file(CssPath, OriginalCss) end,
        renamed(Options),
        ok.

    renamed(Options) ->
        #{content := Content} = fieldnotes:config(), Posts = maps:get(posts, Content),
        Overrides = #{content => Content#{posts => Posts#{path => ~"/dispatches/:entry"}}},
        Home = "priv/views/home.mustache", {ok, Original} = file:read_file(Home),
        ok = file:write_file(Home, binary:replace(Original, ~"/journal/", ~"/dispatches/", [global])),
        try
            Directory = "exports/renamed",
            Manifest = zev:export(fieldnotes, Directory, Options#{prefix => ~"/fieldnotes", overrides => Overrides}),
            [~"/", ~"/dispatches", ~"/dispatches/field-notes/", ~"/dispatches/welcome/"] =
                lists:sort([Path || #{source := Path} <- maps:get(pages, Manifest)]),
            {ok, Feature} = file:read_file(filename:join(Directory, "dispatches/field-notes/index.html")),
            true = binary:match(Feature, ~"/fieldnotes/dispatches/field-notes/feature.css") =/= nomatch,
            true = binary:match(Feature, ~"href=\"/fieldnotes/dispatches/\"") =/= nomatch,
            nomatch = binary:match(Feature, ~"/journal"),
            {ok, Photo} = file:read_file("priv/content/posts/field-notes/photo.png"),
            {ok, Photo} = file:read_file(filename:join(Directory, "dispatches/field-notes/photo.png")),
            false = filelib:is_dir(filename:join(Directory, "journal")),
            ok = zev_static:validate(Directory)
        after ok = file:write_file(Home, Original) end.

    failed(Fun, Expected) -> Expected = failed(Fun), ok.
    failed(Fun) ->
        try Fun() of _ -> error(export_unexpectedly_succeeded)
        catch error:export_unexpectedly_succeeded -> error(export_unexpectedly_succeeded);
            error:Reason -> Reason end.

    files(Directory) ->
        [{Path, file:read_file(Path)} || Path <- lists:sort(filelib:fold_files(Directory, ".*", true,
            fun(Path, Acc) -> [Path | Acc] end, []))].
    """.

static_browser(Root, Published, Env) ->
    Port = zev_tool_http:free_port(), Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    Client = zev_tool_http:open(zev_static_export_check),
    Server = zev_tool_process:start(["deno", "run", "--allow-read=" ++ Published,
        "--allow-net=127.0.0.1", filename:join(Root, "tools/browser/fixtures/static_export_server.ts"),
        Published, integer_to_list(Port)], #{cwd => Published, env => Env}),
    try
        zev_tool_guide:serving(Server, Client, Base, "/", ~"Application-owned home."),
        ct:pal("~ts", [zev_tool_browser:run(Root, "static_export_test.ts", ["-A"], Published,
            [{"ZEV_TEST_BASE", Base}, {"STATIC_EXPORT_SCREENSHOTS",
                filename:join(Root, "_build/static-export-review")} | Env], 180000)])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

standalone(App, Version, Env) ->
    Packages = zev_tool_distribution:packages(),
    Expected = lists:usort(["fieldnotes" | lists:append([maps:get(Name, Packages) || Name <-
        ["zev", "zev_dev", "zev_cli", "zev_content", "zev_markdown", "zev_frontmatter", "zev_static"]])]),
    zev_tool_distribution:closure(App, Expected),
    zev_tool_distribution:locked(App, Version),
    eval(App, Env, "[{ok, {docs_v1, _, _, _, _, _, _}} = code:get_doc(M) || "
        "M <- [zev, zev_static, zev_content]], "
        "{ok, {docs_v1, _, _, _, _, _, Docs}} = code:get_doc(zev), "
        "true = lists:keymember({function, export, 3}, 1, Docs), halt(0)."),
    ok.

%% A deterministic raster asset proves real image decoding after relocation.
image() ->
    Row = <<0, (binary:copy(<<70, 120, 80>>, 1200))/binary>>,
    iolist_to_binary([<<137, "PNG\r\n", 26, "\n">>, chunk(~"IHDR", <<1200:32, 240:32, 8, 2, 0, 0, 0>>),
        chunk(~"IDAT", zlib:compress(binary:copy(Row, 240))), chunk(~"IEND", <<>>)]).
chunk(Kind, Data) -> <<(byte_size(Data)):32, Kind/binary, Data/binary, (erlang:crc32(<<Kind/binary, Data/binary>>)):32>>.
eval(App, Env, Expression) ->
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, Env).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
