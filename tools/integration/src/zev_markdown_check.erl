-module(zev_markdown_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Markdown Guide Test"),
    custom_adapter(Root, Work, Env),
    contains(zev_tool_guide:sample(Root, "markdown_app"), zev_tool_guide:sample(Root, "markdown_linkify")),
    App = zev_tool_guide:generate(Root, Work, "garden", zev_tool_guide:sample(Root, "markdown_dependency"),
        "[kernel, stdlib, zev, zev_markdown]", Env),
    zev_tool_guide:copy_samples(Root, App, [
        {"markdown_app", "src/garden.erl"}, {"markdown_page", "src/garden_article_page.erl"},
        {"markdown_featured", "src/garden_featured_page.erl"}, {"markdown_article", "priv/views/articles/welcome.md"},
        {"markdown_card", "priv/views/components/article_card.mustache"}, {"markdown_home", "priv/views/featured.mustache"},
        {"markdown_tests", "test/garden_markdown_tests.erl"}]),
    ok = file:delete(filename:join(App, "test/garden_home_page_tests.erl")),
    run([filename:join(App, "bin/zev"), "test"], App, Env),
    run(["rebar3", "compile"], App, Env), run(["rebar3", "as", "prod", "release"], App, Env),
    Client = zev_tool_http:open(zev_markdown_check), Port = zev_tool_http:free_port(), Base = base(Port),
    Server = zev_tool_guide:runtime(App, "{ok, _} = application:ensure_all_started(garden), "
        "{ok, _} = zev_dev:start(garden, \".\"), timer:sleep(infinity).", Env, Port),
    try
        zev_tool_guide:serving(Server, Client, Base, "/blog/welcome", <<"Welcome to the garden">>),
        ct:pal("~ts", [zev_tool_browser:run(Root, "markdown_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_TEST_APP", App} | Env], 180000)])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end,
    relocated(App, Work, Env)
end).

custom_adapter(Root, Work, Env) ->
    App = filename:join(Work, "custom"),
    Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
    Deps = [["{", Name, ", \"~> ", Version, "\"}"] || Name <- ["zev_files", "zev_view", "zev_mustache"]],
    ok = zev_tool_files:write(filename:join(App, "rebar.config"), ["{deps, [", lists:join(",", Deps), "]}.\n", zev_tool_registry:entry(Root, Env)]),
    ok = zev_tool_files:write(filename:join(App, "src/garden_custom.app.src"),
        "{application, garden_custom, [{description, \"Custom renderer consumer\"}, {vsn, \"test\"}, {modules, []}, "
        "{applications, [kernel, stdlib, zev_files, zev_view, zev_mustache]}]}.\n"),
    zev_tool_guide:copy_samples(Root, App, [{"custom_markup_adapter", "src/garden_markup.erl"},
        {"custom_markup_tests", "test/garden_markup_tests.erl"}]),
    run(["rebar3", "compile"], App, Env),
    Packages = zev_tool_distribution:packages(),
    zev_tool_distribution:closure(App, lists:usort(["garden_custom" | maps:get("zev_mustache", Packages)])),
    run(["rebar3", "eunit"], App, Env),
    ct:pal("Passed: developer adapter composes markup without zev, zev_markdown, MÖRK or a server.").

relocated(App, Work, Env) ->
    Release = filename:join(Work, "release"), Hidden = filename:join(Work, "sources-hidden"),
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/garden"), Release, fun(_) -> false end),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_markdown_release),
        Server = zev_tool_process:start([filename:join(Release, "bin/garden"), "foreground"],
            #{cwd => Release, env => [{"PORT", integer_to_list(Port)} | zev_tool_release:environment(Env)]}),
        try
            zev_tool_guide:serving(Server, Client, Base, "/blog/welcome", <<"Welcome to the garden">>),
            Welcome = zev_tool_http:get(Client, Base ++ "/blog/welcome"),
            contains(Welcome, <<"<title>Welcome to the garden</title>">>),
            contains(Welcome,
                ~B|<a href="https://garden.example/basil">https://garden.example/basil</a>|),
            [begin
                Html = zev_tool_http:get(Client, Base ++ "/featured/" ++ Name),
                contains(Html, <<"<title>Life in the garden</title>">>),
                contains(Html, list_to_binary("<p class=\"eyebrow\">" ++ Name ++ "</p>"))
            end || Name <- ["Ada", "Bob"]],
            ct:pal("Passed: relocated release, static metadata, nested composition and independent request values.")
        after zev_tool_process:stop(Server), zev_tool_http:close(Client) end
    after ok = file:rename(Hidden, App) end.

base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
