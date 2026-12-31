%% The displayed HTML DSL walkthrough is built outside the umbrella checkout.
-module(zev_html_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    run(["escript", "scripts/generate_html", "--check"], Root, []),
    run(["escript", "scripts/test_html_syntax", "--output", filename:join(Work, "syntax")], Root, []),
    Env = zev_tool_guide:fixture(Root, Work, "HTML DSL consumer"),
    Dependency = zev_tool_guide:sample(Root, "html_install"),
    standalone(Root, Work, Dependency, Env),
    App = zev_tool_guide:generate(Root, Work, "html_notes", Dependency,
        "[kernel, stdlib, zev, zev_html]", Env),
    zev_tool_guide:copy_samples(Root, App, [
        {"html_app", "src/html_notes.erl"},
        {"html_page", "src/html_notes_page.erl"},
        {"html_components", "src/html_notes_components.erl"},
        {"html_layout", "src/html_notes_layout.erl"},
        {"html_badge", "priv/views/components/note_badge.mustache"},
        {"html_mustache_page", "src/html_notes_mustache_page.erl"},
        {"html_mustache_template", "priv/views/layouts/notes.mustache"},
        {"html_tests", "test/html_notes_html_tests.erl"}]),
    ok = file:delete(filename:join(App, "test/html_notes_home_page_tests.erl")),
    ok = zev_tool_files:copy(filename:join(Root, "scripts/fixtures/html_interop_tests.erl"),
        filename:join(App, "test/html_interop_tests.erl")),
    run(["bin/zev", "test"], App, Env),
    run(["bin/zev", "build"], App, Env),
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++
        ["-eval", "#{ip := {0,0,0,0}} = html_notes:config(), halt(0)."],
        App, [{"BIND_IP", "0.0.0.0"} | Env]),
    zev_tool_distribution:closure(App, lists:usort(["html_notes", "zev_html", "zev_cli", "zev_dev" |
        maps:get("zev", zev_tool_distribution:packages())])),
    Fixtures = browser_fixtures(Root, App, Work, Env),
    tailwind(Root, App, Env),
    dev(Root, App, Env, Fixtures),
    run(["bin/zev", "release"], App, Env),
    relocated(App, Work, Env),
    ct:pal("Passed: standalone HTML library and exact dependency closure; displayed generated-app "
        "walkthrough and mixed layouts; Chromium/WebKit parsing; Tailwind source classes; "
        "source-edit/compiler-error recovery; source-hidden relocated release.")
end).

standalone(Root, Work, Dependency, Env) ->
    Consumer = filename:join(Work, "standalone"),
    ok = zev_tool_files:write(filename:join(Consumer, "rebar.config"),
        ["{minimum_otp_vsn, \"28\"}.\n{erl_opts, [warnings_as_errors]}.\n{deps, [", Dependency, "]}.\n",
            zev_tool_registry:entry(Root, Env)]),
    ok = zev_tool_files:write(filename:join(Consumer, "src/html_standalone.app.src"),
        ~"{application, html_standalone, [{vsn, \"0.1.0\"}, {applications, [kernel, stdlib, zev_html]}]}.\n"),
    zev_tool_guide:copy_samples(Root, Consumer, [{"html_components", "src/html_notes_components.erl"}]),
    run(["rebar3", "compile"], Consumer, Env),
    zev_tool_distribution:closure(Consumer, ["html_standalone", "zev_html"]),
    Expression = ~"""
        {ok, _} = application:ensure_all_started(html_standalone),
        {ok, [kernel, stdlib]} = application:get_key(zev_html, applications),
        Tree = html_notes_components:card(#{title => ~"One & two", body => ~"<three>"}),
        Bytes = iolist_to_binary(zev_html:render(Tree)),
        true = binary:match(Bytes, ~"<h3>One &amp; two</h3><p>&lt;three&gt;</p>") =/= nomatch,
        halt(0).
        """,
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(Consumer)] ++ ["-eval", Expression], Consumer, Env),
    shell(Root, Consumer, Env, "html_shell", ~"Zoë &amp; 東京"),
    shell(Root, Consumer, Env, "html_attributes",
        ~"<button aria-controls=\"details\" aria-expanded=\"false\" class=\"button is-saving\" disabled type=\"button\">Details</button>"),
    ct:pal("Passed: standalone element macros and transform-free constructor/attribute shell examples.").

shell(Root, Consumer, Env, Sample, Expected) ->
    %% Preserve bindings across the displayed shell entries. Format the expected
    %% binary as bytes so command-line Unicode encoding cannot change it.
    ShellPath = filename:join(Root, "docs/site/priv/docs/snippets/" ++ Sample ++ ".txt"),
    Shell = io_lib:format(~"""
        {ok, Source} = file:read_file(~tp),
        {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Source)),
        [{dot, Last} | Reversed] = lists:reverse(Tokens),
        Joined = [case T of {dot, A} -> {',', A}; _ -> T end || T <- lists:reverse(Reversed)] ++ [{dot, Last}],
        {ok, Exprs} = erl_parse:parse_exprs(Joined),
        {value, Value, _} = erl_eval:exprs(Exprs, erl_eval:new_bindings()),
        true = is_binary(Value),
        true = binary:match(Value, ~w) =/= nomatch,
        halt(0).
        """, [ShellPath, Expected]),
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(Consumer)] ++
        ["-eval", Shell], Consumer, Env).

browser_fixtures(Root, App, Work, Env) ->
    Source = filename:join(Root, "scripts/fixtures/html_browser_fixtures.erl"),
    Target = filename:join(Work, "html-fixtures.json"),
    Expression = io_lib:format(
        "{ok, html_browser_fixtures} = compile:file(~tp, [{outdir, ~tp}, report, warnings_as_errors]), "
        "true = code:add_patha(~tp), ok = html_browser_fixtures:write(~tp), halt(0).",
        [Source, Work, Work, Target]),
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, Env),
    Target.

tailwind(Root, App, Env) ->
    run(["bin/zev", "add", "tailwind", "--no-preflight"], App, Env),
    Compiler = case os:getenv("ZEV_TAILWIND_TEST_COMPILER") of
        Unset when Unset =:= false; Unset =:= "" ->
            filelib:wildcard(filename:join(Root, "docs/site/_build/tailwind/4.3.3/tailwindcss-*"));
        Path -> [filename:absname(Path)]
    end,
    case Compiler of
        [First | _] -> ok = zev_tool_files:copy(First,
            filename:join(App, "_build/tailwind/4.3.3/" ++ filename:basename(First)));
        [] -> ok
    end,
    Layout = filename:join(App, "src/html_notes_layout.erl"),
    Original = zev_tool_files:read(Layout),
    [Link] = [Line || Line <- binary:split(Original, ~"\n", [global]),
        binary:match(Line, ~"?Link(") =/= nomatch],
    ok = zev_tool_files:replace(Layout, Link,
        string:trim(zev_tool_guide:sample(Root, "html_tailwind_link"), trailing)),
    ok = zev_tool_files:replace(filename:join(App, "priv/views/layouts/notes.mustache"),
        ~"site.css", ~"built/tailwind.css"),
    %% The scripted layout edit can share a filesystem mtime second with the
    %% preceding compile. Match copy_samples/3 by discarding its cached beam.
    [ok = file:delete(Beam) || Beam <- filelib:wildcard(filename:join(App,
        "_build/*/lib/html_notes/ebin/html_notes_layout.beam"))],
    run(["bin/zev", "build"], App, Env),
    Css = zev_tool_files:read(filename:join(App, "priv/static/built/tailwind.css")),
    [contains(Css, Class) || Class <- [~".p-6", ~".p-4", ~".text-2xl", ~".rounded"]].

dev(Root, App, Env, Fixtures) ->
    Port = zev_tool_http:free_port(), Base = base(Port),
    Client = zev_tool_http:open(zev_html_dev),
    Server = zev_tool_process:start([filename:join(App, "bin/zev"), "server", "--port", integer_to_list(Port)],
        #{cwd => App, env => Env, pty => true}),
    try
        serving(Server, Client, Base, ~"Garden notes"),
        zev_tool_process:output(Server, ~"Ze'ev dev: watching", 90000),
        http(Client, Base),
        ct:pal("~ts", [zev_tool_browser:run(Root, "html_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_HTML_FIXTURES", Fixtures} | Env], 180000)]),
        Page = filename:join(App, "src/html_notes_page.erl"),
        Original = zev_tool_files:read(Page),
        Edited = binary:replace(Original, ~"Garden notes", ~"Updated notes", [global]),
        ok = zev_tool_files:write(Page, Edited),
        serving(Server, Client, Base, ~"Updated notes"),
        #{output := Before} = zev_tool_process:snapshot(Server), Offset = byte_size(Before),
        %% A character list is valid Erlang, but a mistake in HTML text.
        Invalid = binary:replace(Edited, ~B|?P(~"Try another title.")|, ~B|?P("Try another title.")|),
        true = Invalid =/= Edited,
        ok = zev_tool_files:write(Page, Invalid),
        zev_tool_process:until(Server, fun(#{output := Bytes}) ->
            binary:match(binary:part(Bytes, Offset, byte_size(Bytes) - Offset),
                ~"compilation failed; the running app is unchanged") =/= nomatch end, 90000),
        #{output := Failed} = zev_tool_process:snapshot(Server),
        contains(binary:part(Failed, Offset, byte_size(Failed) - Offset), ~"HTML text must be a binary"),
        contains(zev_tool_http:get(Client, Base ++ "/notes"), ~"Updated notes"),
        ok = zev_tool_files:write(Page, Original),
        serving(Server, Client, Base, ~"Garden notes"),
        zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

relocated(App, Work, Env) ->
    Release = filename:join(Work, "relocated release"), Hidden = filename:join(Work, "sources-hidden"),
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/html_notes"), Release, fun(_) -> false end),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_dev-*")),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_html-*/src/*.erl")),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_html_release),
        CleanEnv = lists:keystore("PATH", 1, zev_tool_release:environment(Env), {"PATH", "/usr/bin:/bin"}),
        Server = zev_tool_process:start([filename:join(Release, "bin/html_notes"), "foreground"],
            #{cwd => Release, env => [{"PORT", integer_to_list(Port)} | CleanEnv]}),
        try
            serving(Server, Client, Base, ~"Garden notes"),
            http(Client, Base),
            contains(zev_tool_http:get(Client, Base ++ "/static/built/tailwind.css"), ~".p-6")
        after zev_tool_process:stop(Server), zev_tool_http:close(Client) end
    after ok = file:rename(Hidden, App) end.

http(Client, Base) ->
    [begin
        {ok, {{_, 200, _}, Headers, Body}} = zev_tool_http:request(Client, get, {Base ++ Path, []}, []),
        "text/html; charset=utf-8" = proplists:get_value("content-type", Headers),
        [contains(Body, Text) || Text <- [~"<h2>Your notes</h2>", ~"Zoë &amp; 東京",
            ~"Plant &lt;b&gt;peas&lt;/b&gt;.", ~"From Mustache &amp; safely escaped", ~"Garden notebook"]],
        1 = length(binary:matches(Body, ~"<!doctype html>")),
        nomatch = binary:match(Body, ~"&amp;lt;")
    end || Path <- ["/notes", "/notes/mustache"]],
    Empty = zev_tool_http:get(Client, Base ++ "/notes?q=absent"),
    contains(Empty, ~"No matching notes"), contains(Empty, ~"Try another title."),
    nomatch = binary:match(Empty, ~"<h2>Your notes</h2>"),
    {ok, {{_, 200, _}, _, ~""}} = zev_tool_http:request(Client, head, {Base ++ "/notes", []}, []).

serving(Server, Client, Base, Text) -> zev_tool_guide:serving(Server, Client, Base, "/notes", Text).
contains(Bytes, Text) ->
    case binary:match(Bytes, Text) of nomatch -> error({missing_html, Text, Bytes}); _ -> ok end.
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
