-module(zev_tailwind_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Tailwind Integration"),
    Bundle = filename:join(Work, "installed cli"),
    run([zev_tool_registry:source(Root, Env, "scripts/package_cli.sh"), Bundle], Work, Env), Cli = filename:join(Bundle, "bin/zev"),
    Preview = run([Cli, "new", "fieldnotes", "--tailwind", "--dry-run"], Work, Env),
    contains(Preview, <<"tailwind.config">>), App = filename:join(Work, "fieldnotes"), false = filelib:is_dir(App),
    run([Cli, "new", "fieldnotes", "--tailwind"], Work, Env),
    CanonicalCSS = zev_tool_files:read(filename:join(Root, "docs/site/priv/docs/snippets/tailwind_css.txt")),
    CanonicalCSS = zev_tool_files:read(filename:join(App, "assets/tailwind.css")),
    Compiler = compiler(Root), cache(Compiler, App),
    zev_tool_guide:copy_samples(Root, App, [{"tailwind_home", "priv/views/home.mustache"},
        {"tailwind_card", "priv/views/components/member_card.mustache"}, {"tailwind_badge", "priv/views/components/member_badge.mustache"}]),
    ok = zev_tool_files:replace(filename:join(App, "priv/views/components/member_badge.mustache"), <<"class=\"">>,
        <<"class=\"{{#data.active}}bg-cyan-500{{/data.active}}{{^data.active}}bg-indigo-500{{/data.active}} ">>),
    Page = filename:join(App, "src/fieldnotes_home_page.erl"),
    ok = zev_tool_files:replace(Page, <<"#{title =>">>, <<"#{extra_class => <<\"p-11\">>, title =>">>),
    ok = zev_tool_files:write(filename:join(App, "_build/class-decoy.mustache"), <<"<div class=\"p-[999px]\">not a source</div>">>),
    Output = filename:join(App, "priv/static/built/tailwind.css"), run([Cli, "build"], App, Env),
    Css = zev_tool_files:read(Output), [contains(Css, Text) || Text <-
        [<<".p-6">>, <<".rounded-full">>, <<".bg-cyan-500">>, <<".bg-indigo-500">>, <<".p-11">>]], absent(Css, <<"999px">>),
    zev_tool_git:run(["init", "-q"], App, Env), zev_tool_git:run(["add", "."], App, Env),
    Tracked = binary:split(zev_tool_git:run(["ls-files", "-z"], App, Env), <<0>>, [global, trim_all]),
    [true = lists:member(Name, Tracked) || Name <-
        [<<"assets/tailwind.css">>, <<"tailwind.config">>, <<"priv/static/site.css">>, <<"rebar.config.script">>]],
    false = lists:any(fun(Name) -> case Name of <<"_build/", _/binary>> -> true; _ -> Name =:= <<"priv/static/built/tailwind.css">> end end, Tracked),
    zev_tool_git:run(["-c", "commit.gpgsign=false", "commit", "-qm", "Source, no generated CSS"], App, Env),
    Fresh = filename:join(Work, "clean checkout"), zev_tool_git:run(["clone", "-q", App, Fresh], Work, Env),
    false = filelib:is_file(filename:join(Fresh, "priv/static/built/tailwind.css")), cache(Compiler, Fresh),
    run([Cli, "build"], Fresh, Env), Css = zev_tool_files:read(filename:join(Fresh, "priv/static/built/tailwind.css")),
    Source = filename:join(App, "assets/tailwind.css"), Template = filename:join(App, "priv/views/components/member_card.mustache"),
    OriginalCss = zev_tool_files:read(Source), OriginalTemplate = zev_tool_files:read(Template),
    reload(Root, Cli, App, Env, Source, Template, Page, Output, OriginalCss, OriginalTemplate, Css),
    ok = zev_tool_files:write(Source, [OriginalCss, "\n@import \"./missing.css\";\n"]),
    #{status := 1, output := Failure} = zev_tool_process:capture([Cli, "release"], #{cwd => App, env => Env}, 180000),
    contains(Failure, <<"Tailwind compilation failed">>), false = filelib:is_dir(filename:join(App, "_build/prod/rel/fieldnotes")),
    ok = zev_tool_files:write(Source, OriginalCss), run([Cli, "release"], App, Env),
    Release = filename:join(App, "_build/prod/rel/fieldnotes"),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_tailwind-*")), [] = filelib:wildcard(filename:join(Release, "lib/zev_dev-*")),
    Moved = filename:join(Work, "relocated release"), ok = zev_tool_files:copy(Release, Moved, fun(_) -> false end),
    [_] = filelib:wildcard(filename:join(Moved, "lib/fieldnotes-*/priv/static/built/tailwind.css")), relocated(Moved, Env),
    Existing = existing(Cli, Work, Env, "existing_app"),
    PreviewNo = run([Cli, "add", "tailwind", "--dry-run"], Existing, Env),
    contains(PreviewNo, <<"Preflight: disabled">>), absent(PreviewNo, <<"[y/N]">>),
    false = filelib:is_file(filename:join(Existing, "tailwind.config")),
    Noninteractive = run([Cli, "add", "tailwind"], Existing, Env), absent(Noninteractive, <<"[y/N]">>),
    existing_css(Existing, false),
    browser_reset(Root, Cli, Existing, Env, Compiler, false),
    Enabled = existing(Cli, Work, Env, "enabled_app"),
    PreviewYes = run([Cli, "add", "tailwind", "--preflight", "--dry-run"], Enabled, Env),
    contains(PreviewYes, <<"Preflight: enabled">>), absent(PreviewYes, <<"[y/N]">>),
    false = filelib:is_file(filename:join(Enabled, "tailwind.config")),
    explicit(Cli, Enabled, Env, "--preflight"), existing_css(Enabled, true),
    browser_reset(Root, Cli, Enabled, Env, Compiler, true),
    Disabled = existing(Cli, Work, Env, "disabled_app"),
    explicit(Cli, Disabled, Env, "--no-preflight"), existing_css(Disabled, false),
    [begin
        Target = existing(Cli, Work, Env, Name),
        interactive(Cli, Target, Env, Answer, Choice, DryRun), existing_css(Target, Choice)
    end || {Name, Answer, Choice, DryRun} <- [{"yes_app", <<"YES\n">>, true, false},
        {"no_app", <<"n\n">>, false, false}, {"enter_app", <<"\n">>, false, true},
        {"invalid_app", <<"maybe\n">>, true, true}, {"eof_app", <<4>>, false, true}]],
    ct:pal("Passed: new-app Preflight, existing-app interactive/explicit/noninteractive choices, "
        "dry runs and unchanged existing CSS; browser reset in Chromium/WebKit; nested components, "
        "Git ignores, clean checkout, CSS/Erlang failure recovery, rapid saves, shutdown and relocated releases.")
end).

existing(Cli, Work, Env, Name) ->
    run([Cli, "new", Name], Work, Env),
    filename:join(Work, Name).

existing_css(App, Preflight) ->
    CSS = zev_tool_files:read(filename:join(App, "assets/tailwind.css")),
    contains(CSS, <<"@import \"../priv/static/site.css\" layer(components);">>),
    %% The original non-Tailwind stylesheet is retained, including its font rules.
    contains(zev_tool_files:read(filename:join(App, "priv/static/site.css")), <<"font-family: system-ui">>),
    case Preflight of
        true -> contains(CSS, <<"@import \"tailwindcss\" source(none);">>), absent(CSS, <<"theme.css">>);
        false -> contains(CSS, <<"theme.css">>), contains(CSS, <<"Theme and utilities preserve">>)
    end.

explicit(Cli, App, Env, Flag) ->
    Process = zev_tool_process:start([Cli, "add", "tailwind", Flag], #{cwd => App, env => Env, pty => true}),
    try
        #{status := 0, output := Output} = zev_tool_process:until(Process,
            fun(#{status := S}) -> S =/= running end, 15000),
        absent(Output, <<"[y/N]">>)
    after zev_tool_process:stop(Process) end.

interactive(Cli, App, Env, Answer, Choice, DryRun) ->
    Flags = case DryRun of true -> ["--dry-run"]; false -> [] end,
    Process = zev_tool_process:start([Cli, "add", "tailwind" | Flags],
        #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_process:output(Process, <<"\\[y/N\\]">>, 15000),
        false = filelib:is_file(filename:join(App, "tailwind.config")),
        ok = zev_tool_process:send(Process, Answer),
        case Answer of
            <<"maybe\n">> ->
                zev_tool_process:output(Process, <<"Please enter y or n">>, 15000),
                ok = zev_tool_process:send(Process, <<"y\n">>);
            _ -> ok
        end,
        #{status := 0, output := Output} = zev_tool_process:until(Process,
            fun(#{status := S}) -> S =/= running end, 15000),
        contains(Output, case Choice of true -> <<"Preflight: enabled">>; false -> <<"Preflight: disabled">> end),
        HasConfig = not DryRun,
        HasConfig = filelib:is_file(filename:join(App, "tailwind.config"))
    after zev_tool_process:stop(Process) end,
    case DryRun of
        true -> run([Cli, "add", "tailwind", case Choice of true -> "--preflight"; false -> "--no-preflight" end], App, Env);
        false -> ok
    end.

browser_reset(Root, Cli, App, Env, Compiler, Preflight) ->
    cache(Compiler, App),
    Port = zev_tool_http:free_port(), Base = base(Port),
    Server = zev_tool_process:start([Cli, "server", "--port", integer_to_list(Port)],
        #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_process:output(Server, <<"Ze'ev dev: watching">>, 90000),
        ct:pal("~ts", [zev_tool_browser:run(Root, "tailwind_test.ts", ["-A"], Root,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_TEST_PREFLIGHT", atom_to_list(Preflight)} | Env], 180000)]),
        zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server) end.

compiler(Root) ->
    case os:getenv("ZEV_TAILWIND_TEST_COMPILER") of
        Unset when Unset =:= false; Unset =:= "" -> case filelib:wildcard(filename:join(Root, "docs/site/_build/tailwind/4.3.3/tailwindcss-*")) of
            [] -> undefined; [First | _] -> First end;
        Path -> filename:absname(Path)
    end.
cache(undefined, _) -> ok;
cache(Compiler, App) -> zev_tool_files:copy(Compiler,
    filename:join(App, "_build/tailwind/4.3.3/" ++ filename:basename(Compiler))).

reload(Root, Cli, App, Env, Source, Template, Page, Output, OriginalCss, OriginalTemplate, Css) ->
    Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_tailwind_check),
    Server = zev_tool_process:start([Cli, "server", "--port", integer_to_list(Port)], #{cwd => App, env => Env, pty => true}),
    try
        serving(Server, Client, Base, <<"A small team">>), zev_tool_process:output(Server, <<"Ze'ev dev: watching">>, 90000),
        zev_tool_process:output(Server, <<"Ze'ev app fieldnotes started\\.">>, 90000),
        ct:pal("~ts", [zev_tool_browser:run(Root, "tailwind_test.ts", ["-A"], Root, [{"ZEV_TEST_BASE", Base} | Env], 180000)]),
        ok = zev_tool_files:write(Source, [OriginalCss, "\n@import \"./missing.css\";\n"]),
        ok = zev_tool_files:write(Template, update(OriginalTemplate, <<"Updated team">>, <<"p-8">>)),
        zev_tool_process:output(Server, <<"keeping the last working page and styles">>, 90000),
        Html = get(Client, Base), contains(Html, <<"A small team">>), absent(Html, <<"Updated team">>), Css = zev_tool_files:read(Output),
        ok = zev_tool_files:write(Source, OriginalCss),
        ok = zev_tool_files:write(Template, binary:replace(OriginalTemplate, <<"A small team">>, <<"Intermediate team">>, [global])),
        ok = zev_tool_files:write(Template, update(OriginalTemplate, <<"Recovered team">>, <<"p-8">>)),
        serving(Server, Client, Base, <<"Recovered team">>), contains(zev_tool_files:read(Output), <<".p-8">>),
        Builds = builds(Server), timer:sleep(2000), Builds = builds(Server), no_staged(App),
        OriginalPage = zev_tool_files:read(Page), WorkingCss = zev_tool_files:read(Output), Offset = offset(Server),
        ok = zev_tool_files:write(Page, [binary:replace(OriginalPage, <<"p-11">>, <<"p-12">>, [global]), "\ninvalid erlang\n"]),
        zev_tool_process:until(Server, fun(#{output := Bytes}) ->
            binary:match(binary:part(Bytes, Offset, byte_size(Bytes) - Offset),
                <<"compilation failed; the running app is unchanged">>) =/= nomatch end, 90000),
        contains(get(Client, Base), <<"Welcome to fieldnotes">>), WorkingCss = zev_tool_files:read(Output), no_staged(App),
        ok = zev_tool_files:write(Page, binary:replace(binary:replace(OriginalPage, <<"p-11">>, <<"p-12">>, [global]),
            <<"Welcome to fieldnotes">>, <<"Code and CSS reloaded">>, [global])),
        serving(Server, Client, Base, <<"Code and CSS reloaded">>), contains(zev_tool_files:read(Output), <<".p-12">>),
        Expected = Builds + 2, Expected = builds(Server), zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

relocated(Release, Env) ->
    Port = zev_tool_http:free_port(), Base = base(Port), Client = zev_tool_http:open(zev_tailwind_release),
    CleanEnv = lists:keystore("PATH", 1, zev_tool_release:environment(Env), {"PATH", "/usr/bin:/bin"}),
    Server = zev_tool_process:start([filename:join(Release, "bin/fieldnotes"), "foreground"],
        #{cwd => Release, env => [{"PORT", integer_to_list(Port)} | CleanEnv]}),
    try
        serving(Server, Client, Base, <<"Recovered team">>),
        {ok, {{_, 200, _}, _, Css}} = zev_tool_http:request(Client, get, {Base ++ "/static/built/tailwind.css", []}, []),
        contains(Css, <<".p-8">>)
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.
update(Source, Title, Padding) -> binary:replace(binary:replace(Source, <<"A small team">>, Title, [global]), <<"p-6">>, Padding, [global]).
%% The compiler prints one version banner per build. With CI=true it colours
%% the banner, so count the plain text and not its decorative symbol.
builds(Server) ->
    #{output := Output} = zev_tool_process:snapshot(Server),
    Plain = re:replace(Output, <<"\e\\[[0-9;]*m">>, <<>>, [global, {return, binary}]),
    length(binary:matches(Plain, <<"tailwindcss v">>)).
offset(Server) -> #{output := Output} = zev_tool_process:snapshot(Server), byte_size(Output).
no_staged(App) -> [] = filelib:wildcard(filename:join(App, "_build/tailwind/css-*.css")).
serving(Server, Client, Base, Text) -> zev_tool_guide:serving(Server, Client, Base, "/", Text).
get(Client, Base) -> zev_tool_http:get(Client, Base ++ "/").
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
absent(Bytes, Text) -> nomatch = binary:match(Bytes, Text), ok.
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
