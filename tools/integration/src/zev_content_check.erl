-module(zev_content_check).
-export([check/1, blog/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Content Guide Test"),
    App = zev_tool_guide:generate(Root, Work, "garden", zev_tool_guide:sample(Root, "content_dependencies"),
        "[kernel, stdlib, zev, zev_content, zev_frontmatter, zev_markdown]", Env),
    zev_tool_guide:copy_samples(Root, App, [
        {"content_app", "src/garden.erl"}, {"content_article", "priv/views/articles/welcome-file.md"},
        {"content_bundle", "priv/views/articles/my-trip/my-trip.md"}, {"content_about", "priv/views/about.mustache"},
        {"content_note", "priv/views/notes/reminder.mustache"}, {"content_listing_page", "src/garden_articles_page.erl"},
        {"content_listing_template", "priv/views/articles_index.mustache"}, {"content_about_page", "src/garden_about_page.erl"},
        {"content_tests", "test/garden_content_tests.erl"}]),
    [ok = zev_tool_files:write(filename:join(App, "priv/views/articles/my-trip/" ++ Name), image(Color)) ||
        {Name, Color} <- photos()],
    Css = filename:join(App, "priv/static/site.css"),
    ok = zev_tool_files:write(Css, [zev_tool_files:read(Css), "\n", zev_tool_guide:sample(Root, "content_style")]),
    ok = file:delete(filename:join(App, "test/garden_home_page_tests.erl")),
    run([filename:join(App, "bin/zev"), "test"], App, Env), run(["rebar3", "compile"], App, Env),
    Sample = zev_tool_guide:expression(Root, "content_load"),
    Expression = unicode:characters_to_list(["Result = begin ", Sample, " end, {ok, #{slug := <<\"welcome\">>}} = Result, halt(0)."]),
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, Env),
    ct:pal("Passed: explicit content loader and article lookup."),
    run(["rebar3", "as", "prod", "release"], App, Env),
    Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_content_check),
    Server = zev_tool_guide:runtime(App, "{ok, _} = application:ensure_all_started(garden), "
        "{ok, _} = zev_dev:start(garden, \".\"), timer:sleep(infinity).", Env, Port),
    try
        zev_tool_guide:serving(Server, Client, Base, "/journal/welcome/", <<"Welcome to the garden">>),
        check_http(Client, Base),
        ct:pal("~ts", [zev_tool_browser:run(Root, "content_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_TEST_APP", App} | Env], 180000)])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end,
    relocated(App, Work, Env)
end).

%% The optional-library command and generator must work in an independently
%% built application, including one whose home page already belongs to its user.
blog(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Generated Content Test"),
    Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
    Cli = zev_tool_registry:source(Root, Env, "bin/zev"),
    run([Cli, "new", "blog_app"], Work, Env),
    App = filename:join(Work, "blog_app"),
    Owned = ["priv/views/home.mustache", "priv/views/layouts/site.mustache", "priv/static/site.css"],
    [ok = zev_tool_files:write(filename:join(App, Name), [zev_tool_files:read(filename:join(App, Name)),
        "\n<!-- application-owned -->\n"]) || Name <- lists:sublist(Owned, 2)],
    ok = zev_tool_files:write(filename:join(App, "priv/static/owned.txt"), ~"application-owned"),
    Preserved = [{Name, zev_tool_files:read(filename:join(App, Name))} || Name <- Owned],
    Before = authored(App),
    run([Cli, "add", "content", "--dry-run"], App, Env), Before = authored(App),
    run([Cli, "add", "content"], App, Env), Added = authored(App),
    requirements(App, Version),
    run([Cli, "add", "content"], App, Env), Added = authored(App),
    Command = [Cli, "generate", "blog", "posts", "--path", "/journal"],
    run(Command ++ ["--dry-run"], App, Env), Added = authored(App),
    run(Command, App, Env), Generated = authored(App),
    refused(Command, App, Env), Generated = authored(App),
    refused([Cli, "generate", "blog", "other", "--path", "/"], App, Env), Generated = authored(App),
    [Bytes = zev_tool_files:read(filename:join(App, Name)) || {Name, Bytes} <- Preserved],
    %% A fresh app also gets optional dependencies through the generator alone.
    run([Cli, "new", "fresh_blog"], Work, Env), Fresh = filename:join(Work, "fresh_blog"),
    run([Cli, "generate", "blog", "notes", "--path", "/notes"], Fresh, Env),
    requirements(Fresh, Version),
    contains(zev_tool_files:read(filename:join(Fresh, "rebar.config")), ~"zev_content"),
    run(["bin/zev", "test"], Fresh, Env),
    zev_tool_distribution:locked(Fresh, Version),
    blog_posts(App),
    run(["bin/zev", "test"], App, Env),
    run(["bin/zev", "build"], App, Env),
    Packages = zev_tool_distribution:packages(),
    Expected = lists:usort(["blog_app" | lists:append([maps:get(Name, Packages) ||
        Name <- ["zev", "zev_dev", "zev_cli", "zev_content", "zev_markdown", "zev_frontmatter"]])]),
    zev_tool_distribution:closure(App, Expected),
    zev_tool_distribution:locked(App, Version),
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval",
        "[{ok, {docs_v1, _, _, _, _, _, _}} = code:get_doc(M) || M <- [zev_content, zev_markdown]], halt(0)."], App, Env),
    Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_blog_check),
    Server = zev_tool_process:start([filename:join(App, "bin/zev"), "server", "--port", integer_to_list(Port)],
        #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_guide:serving(Server, Client, Base, "/journal", ~"Field notes"),
        contains(zev_tool_http:get(Client, Base ++ "/"), ~"application-owned"),
        ct:pal("~ts", [zev_tool_browser:run(Root, "content_blog_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_TEST_APP", App} | Env], 240000)]),
        zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end,
    %% Changing only the collection path moves its index, links and local assets.
    Source = filename:join(App, "src/blog_app.erl"),
    ok = zev_tool_files:replace(Source, ~"/journal/:entry", ~"/dispatches/:entry"),
    [ok = file:delete(Beam) || Beam <- filelib:wildcard(filename:join(App,
        "_build/*/lib/blog_app/ebin/blog_app.beam"))],
    run(["bin/zev", "release"], App, Env),
    blog_relocated(App, Work, Env),
    ct:pal("Passed: generated content setup, previews, idempotence/refusals, preserved application files, "
        "standalone pins and Docs, browser reloads, renamed prefix and source-hidden relocated release.")
end).

requirements(App, Version) ->
    zev_tool_distribution:requirements(App, Version,
        [zev, zev_cli, zev_dev, zev_content, zev_markdown, zev_frontmatter]).

blog_posts(App) ->
    Directory = filename:join(App, "priv/content/posts"),
    %% Lexical timestamp order differs from chronological UTC order here.
    [ok = zev_tool_files:write(filename:join(Directory, File), Content) || {File, Content} <- [
        {"offset-first.md", ~"---\ntitle: Offset first\ndate: \"2031-01-01T00:30:00+02:00\"\n---\n# Offset first\n"},
        {"offset-second.md", ~"---\ntitle: Offset second\ndate: \"2030-12-31T23:00:00Z\"\n---\n# Offset second\n"},
        {"undated.md", ~"---\ntitle: Undated note\n---\n# Undated note\n"},
        {"draft.md", ~"---\ntitle: Hidden draft\ndate: \"2032-01-01\"\ndraft: true\n---\n# Hidden draft\n"}]],
    ok = zev_tool_files:write(filename:join(Directory, "field-notes/photo.png"), image({70, 120, 80})),
    Feature = filename:join(Directory, "field-notes/index.md"),
    ok = zev_tool_files:write(Feature, [zev_tool_files:read(Feature), "\n![Local landscape](photo.png)\n"]).

blog_relocated(App, Work, Env) ->
    Release = filename:join(Work, "blog-release"), Hidden = filename:join(Work, "blog-sources-hidden"),
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/blog_app"), Release, fun(_) -> false end),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_blog_release),
        Server = zev_tool_process:start([filename:join(Release, "bin/blog_app"), "foreground"],
            #{cwd => Release, env => [{"PORT", integer_to_list(Port)} | zev_tool_release:environment(Env)]}),
        try
            zev_tool_guide:serving(Server, Client, Base, "/dispatches", ~"Field notes"),
            Index = zev_tool_http:get(Client, Base ++ "/dispatches"),
            contains(Index, ~"href=\"/dispatches/field-notes/\""),
            Feature = zev_tool_http:get(Client, Base ++ "/dispatches/field-notes/"),
            contains(Feature, ~"/dispatches/field-notes/feature.css"),
            contains(Feature, ~"href=\"/dispatches\""),
            contains(Feature, ~"photo.png"),
            Native = zev_tool_http:get(Client, Base ++ "/dispatches/welcome/"),
            contains(Native, ~"href=\"/dispatches\""),
            [nomatch = binary:match(Html, ~"/journal") || Html <- [Index, Feature, Native]],
            Image = image({70, 120, 80}), Image = zev_tool_http:get(Client, Base ++ "/dispatches/field-notes/photo.png"),
            contains(zev_tool_http:get(Client, Base ++ "/dispatches/field-notes/feature.css"), ~"{"),
            [begin {ok, {{_, 404, _}, _, _}} = request(Client, Base, Path, get) end || Path <-
                ["/journal", "/journal/welcome/", "/journal/field-notes/photo.png", "/journal/field-notes/feature.css",
                    "/dispatches/draft/"]],
            {ok, {{_, 200, _}, _, <<>>}} = request(Client, Base, "/dispatches/welcome/", head),
            ~"application-owned" = zev_tool_http:get(Client, Base ++ "/static/owned.txt")
        after zev_tool_process:stop(Server), zev_tool_http:close(Client) end
    after ok = file:rename(Hidden, App) end.

authored(App) ->
    Files = lists:append([[filename:join(Directory, Name) || Name <- filelib:wildcard("**/*", filename:join(App, Directory)),
        filelib:is_regular(filename:join([App, Directory, Name]))] || Directory <- ["src", "priv", "test", "docs"]]),
    [{Name, file:read_file(filename:join(App, Name))} || Name <- lists:sort(["rebar.config" | Files])].

refused(Command, App, Env) ->
    #{status := Status} = zev_tool_process:capture(Command, #{cwd => App, env => Env}, 180000),
    true = Status =/= 0, ok.

check_http(Client, Base) ->
    [begin {ok, {{_, 200, _}, _, _}} = request(Client, Base, Path, get) end || Path <-
        ["/about", "/journal", "/journal/welcome/", "/notes/reminder/", "/journal/my-trip/"]],
    {ok, {{_, 200, _}, _, <<>>}} = request(Client, Base, "/journal/welcome/", head),
    [begin
        Path = "/journal/my-trip/" ++ Name,
        {ok, {{_, 200, _}, Headers, Image}} = request(Client, Base, Path, get),
        "image/png" = proplists:get_value("content-type", Headers), Image = image(Color),
        {ok, {{_, 200, _}, _, <<>>}} = request(Client, Base, Path, head)
    end || {Name, Color} <- photos()],
    contains(zev_tool_http:get(Client, Base ++ "/journal/welcome/"), <<"<title>Welcome to the garden</title>">>),
    contains(zev_tool_http:get(Client, Base ++ "/journal"), <<"href=\"/journal/welcome/\"">>).

relocated(App, Work, Env) ->
    Release = filename:join(Work, "release"), Hidden = filename:join(Work, "sources-hidden"),
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/garden"), Release, fun(_) -> false end),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_content_release),
        Server = zev_tool_process:start([filename:join(Release, "bin/garden"), "foreground"],
            #{cwd => Release, env => [{"PORT", integer_to_list(Port)} | zev_tool_release:environment(Env)]}),
        try
            zev_tool_guide:serving(Server, Client, Base, "/journal/welcome/", <<"Welcome to the garden">>),
            check_http(Client, Base),
            ct:pal("Passed: relocated release, bundles and images, fixed/dynamic routes, metadata, listings and bodyless HEAD.")
        after zev_tool_process:stop(Server), zev_tool_http:close(Client) end
    after ok = file:rename(Hidden, App) end.

%% Deterministic PNG fixtures; guide readers provide their own photos.
photos() -> [{"photo-1.png", {70, 120, 80}}, {"photo-2.png", {110, 150, 190}}].
image({R, G, B}) ->
    Row = <<0, (binary:copy(<<R, G, B>>, 1200))/binary>>,
    iolist_to_binary([<<137, "PNG\r\n", 26, "\n">>, chunk(<<"IHDR">>, <<1200:32, 240:32, 8, 2, 0, 0, 0>>),
        chunk(<<"IDAT">>, zlib:compress(binary:copy(Row, 240))), chunk(<<"IEND">>, <<>>)]).
chunk(Kind, Data) -> <<(byte_size(Data)):32, Kind/binary, Data/binary, (erlang:crc32(<<Kind/binary, Data/binary>>)):32>>.
request(Client, Base, Path, Method) -> zev_tool_http:request(Client, Method, {Base ++ Path, []}, [{timeout, 5000}]).
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
