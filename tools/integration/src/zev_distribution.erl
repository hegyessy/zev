-module(zev_distribution).
-export([check/2]).

check(Root, Options) ->
    All = zev_tool_distribution:packages(),
    Names = proplists:get_value(packages, Options, lists:sort(maps:keys(All))),
    %% Published tags retain their requirements; check the current source minimum.
    lists:foreach(fun(Name) ->
        case maps:is_key(Name, All) of true -> ok; false -> error({unknown_package, Name}) end,
        {ok, Config} = file:consult(filename:join([Root, "apps", Name, "rebar.config"])),
        "28" = proplists:get_value(minimum_otp_vsn, Config)
    end, Names),
    zev_tool_files:temporary(fun(Work) ->
        Initial = zev_tool_git:environment("Distribution Test"),
        Version = zev_tool_distribution:metadata(Root, ["--current"], Initial),
        Published = proplists:get_value(published, Options, false),
        Env = zev_tool_registry:fixture(Root, Work, Published, Initial),
        [package(Root, Work, Name, maps:get(Name, All), Version, Env) || Name <- Names],
        case proplists:is_defined(packages, Options) of
            true -> ct:pal("Selected independent package checks passed.");
            false ->
                Fresh = application_consumer(Root, Work, All, Env),
                case proplists:get_value(integration, Options, false) of
                    true -> integration(Root, Env);
                    false -> ok
                end,
                case Published of
                    true -> ok;
                    false -> upgrade(Root, zev_tool_registry:source(Root, Env, ""), Fresh, Version, Env)
                end
        end,
        ct:pal("Distribution checks passed.")
    end).

package(Root, Work, Name, Expected, Version, Env) ->
    Consumer = filename:join(Work, Name), Registry = zev_tool_registry:entry(Root, Env),
    ok = zev_tool_files:write(filename:join(Consumer, "rebar.config"),
        [Registry, "\n{deps, [{", Name, ", \"~> ", Version, "\"}]}.\n"]),
    run(["rebar3", "compile"], Consumer, Env),
    ok = zev_tool_distribution:closure(Consumer, Expected),
    %% Packages leave their tests in the repository. Run them against the
    %% installed files, which must be complete enough to build again.
    Source = filename:join([Work, "package tests", Name]),
    ok = zev_tool_files:copy(filename:join([Consumer, "_build/default/lib", Name]), Source,
        fun(File) -> lists:member(File, ["ebin", "test"]) end),
    Tests = filename:join([Root, "apps", Name, "test"]),
    case filelib:is_dir(Tests) of
        true -> ok = zev_tool_files:copy(Tests, filename:join(Source, "test"));
        false -> ok
    end,
    Config = filename:join(Source, "rebar.config"),
    ok = zev_tool_files:write(Config, [zev_tool_files:read(Config), "\n", Registry]),
    %% Some packages have no local tests. Require rebar3 to reach the
    %% next task even when there is no EUnit pass count to check.
    Result = run(["rebar3", "do", "eunit,", "version"], Source, Env),
    case re:run(Result, ~B"rebar [0-9].* on Erlang/OTP [0-9].*\s*\z", [{capture, none}]) of
        match -> ok;
        nomatch -> error({incomplete_package_tests, Name})
    end,
    ct:pal("Independent package build and tests passed: ~ts", [Name]).

application_consumer(Root, Work, All, Env) ->
    run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", "consumer_app"], Work, Env),
    App = filename:join(Work, "consumer_app"),
    false = filelib:is_dir(filename:join(App, "vendor")),
    false = filelib:is_file(filename:join(App, "rebar.lock")),
    run(["bin/zev", "g", "page", "hello", "--path", "/hello/:name"], App, Env),
    run(["bin/zev", "build"], App, Env), run(["bin/zev", "test"], App, Env),
    Expected = lists:usort(maps:get("zev", All) ++ ["zev_dev", "zev_cli", "consumer_app"]),
    ok = zev_tool_distribution:closure(App, Expected),
    true = filelib:is_file(filename:join(Work,
        "zev_cli/_build/default/lib/zev_cli/priv/bin/zev")),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    zev_tool_git:run(["init", "-q", "-b", "main"], App, Env),
    commit(App, Env, "Generated application and lockfile"),
    Fresh = filename:join(Work, "fresh clone"),
    zev_tool_git:run(["clone", "-q", App, Fresh], Work, Env),
    false = filelib:is_dir(filename:join(Fresh, "_build")),
    run(["bin/zev", "test"], Fresh, Env),
    Lock = zev_tool_files:read(filename:join(Fresh, "rebar.lock")),
    run([filename:join(Fresh, "bin/zev"), "new", "second_app"], Work, Env),
    true = filelib:is_file(filename:join(Work, "second_app/src/second_app.erl")),
    ct:pal("Fresh-clone build, unchanged lockfile, and dependency-hosted generator passed."),
    Fresh.

integration(Root, Env) ->
    zev_skills_check:check(Root),
    run([zev_tool_registry:source(Root, Env, "scripts/test_cli.sh")], Root, Env),
    %% Run the same checks as the standalone suites in this test process.
    %% A terminated nested escript can otherwise report a successful exit.
    zev_user_guides:check(Root),
    run([zev_tool_registry:source(Root, Env, "scripts/test_docs.sh"), "--readme-only"], Root, Env),
    zev_docs_cli:check(Root, undefined),
    zev_supabase_setup_check:check(Root),
    zev_generators:check(Root),
    zev_content_check:blog(Root),
    zev_static_export_check:check(Root),
    zev_reload_check:check(Root),
    zev_html_check:check(Root),
    zev_asset_manifest_check:check(Root),
    zev_tailwind_check:check(Root).

upgrade(Root, Repo, Fresh, Version, Env0) ->
    Env = [{"ZEV_TAILWIND_SKIP", "1"} | Env0],
    ConfigPath = filename:join(Fresh, "rebar.config"),
    Optional = [["    {", Name, ", \"~> ", Version, "\"},\n"] || Name <- ["zev_session", "zev_csrf", "zev_sqlite"]],
    ok = zev_tool_files:write(ConfigPath, binary:replace(zev_tool_files:read(ConfigPath),
        <<"{deps, [\n">>, iolist_to_binary(["{deps, [\n", Optional]))),
    run(["bin/zev", "add", "tailwind"], Fresh, Env),
    run(["bin/zev", "build"], Fresh, Env),
    Before = [{Name, zev_tool_files:read(filename:join(Fresh, Name))} ||
        Name <- ["rebar.config", "rebar.config.script", "rebar.lock"]],
    SkillManifest = filename:join(Fresh, ".agents/skills/zev-app/.zev-skill-manifest"),
    SkillBefore = zev_tool_files:read(SkillManifest),
    Next = zev_tool_distribution:metadata(Root, ["--next", binary_to_list(Version)], Env),
    run(["escript", filename:join(Repo, "scripts/release_metadata"),
        "--version", binary_to_list(Next)], Repo, Env),
    commit(Repo, Env, "Simulated next release"),
    ok = zev_tool_registry:publish(Repo),
    Snippet = zev_tool_files:read(filename:join(Root, "docs/site/priv/docs/snippets/cli_upgrade.txt")),
    [DryRun, Upgrade] = [binary_to_list(Line) || Line <- binary:split(Snippet, <<"\n">>, [global]), Line =/= <<>>],
    run(string:lexemes(DryRun, " "), Fresh, Env),
    [Data = zev_tool_files:read(filename:join(Fresh, Name)) || {Name, Data} <- Before],
    run(string:lexemes(Upgrade, " "), Fresh, Env),
    [begin
        Expected = binary:replace(Data, <<"~> ", Version/binary>>, <<"~> ", Next/binary>>, [global]),
        Expected = zev_tool_files:read(filename:join(Fresh, Name))
    end || {Name, Data} <- Before, Name =/= "rebar.lock"],
    run(["bin/zev", "upgrade", "v" ++ binary_to_list(Next)], Fresh, Env),
    Pins = zev_tool_distribution:locked_versions(Fresh),
    %% zev, its seven bundle packages, zev_cli, zev_dev, sessions, CSRF, SQLite storage and Tailwind.
    15 = length(Pins),
    [Next] = lists:usort([list_to_binary(V) || {_, V} <- Pins]),
    %% Dependency upgrades leave installed guidance alone until explicitly refreshed.
    SkillBefore = zev_tool_files:read(SkillManifest),
    run(["bin/zev", "skills", "update"], Fresh, Env),
    SkillAfter = zev_tool_files:read(SkillManifest),
    true = SkillBefore =/= SkillAfter,
    true = binary:match(SkillAfter, <<"cli\t", Next/binary, "\n">>) =/= nomatch,
    Pins = zev_tool_distribution:locked_versions(Fresh),
    ct:pal("Coordinated dependency upgrade passed, including Tailwind and all transitive packages.").

commit(Directory, Env, Message) -> zev_tool_git:commit(Directory, Env, Message).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env).
