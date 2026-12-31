%% Install the exact optional-library snippets into a fresh generated application.
-module(zev_optional_install).
-export([check/3]).

check(Root, Published, Command) ->
    zev_tool_files:temporary(fun(Work) ->
        Env = zev_tool_registry:fixture(Root, Work, Published,
            [{"ZEV_DATABASE", false} | zev_tool_git:environment("Optional Install Test")]),
        Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
        Cli = case Command of undefined -> zev_tool_registry:source(Root, Env, "bin/zev"); _ -> Command end,
        run([Cli, "new", "optional_app"], Work, Env),
        App = filename:join(Work, "optional_app"),
        Snippets = [string:trim(zev_tool_files:read(filename:join(Root,
            "docs/site/priv/docs/snippets/" ++ Name ++ ".txt"))) ||
            Name <- ["form_dependencies", "database_setup_dependency", "sessions_cors_dependency"]],
        [true = binary:match(Snippet, <<"~> ", Version/binary>>) =/= nomatch || Snippet <- Snippets],
        ok = zev_tool_files:replace(filename:join(App, "rebar.config"), <<"{deps, [">>,
            [<<"{deps, [\n    ">>, lists:join(<<",\n    ">>, Snippets), <<",">>]),
        ok = zev_tool_files:replace(filename:join(App, "src/optional_app.app.src"),
            <<"[kernel, stdlib, zev]">>, <<"[kernel, stdlib, zev, zev_session, zev_csrf, zev_store, zev_sqlite, zev_cors]">>),
        run(["rebar3", "compile"], App, Env),
        Packages = zev_tool_distribution:packages(),
        ok = zev_tool_distribution:closure(App, lists:usort(["optional_app" | lists:append(
            [maps:get(Name, Packages) || Name <- ["zev_dev", "zev_cli", "zev_csrf", "zev_sqlite", "zev_cors"]])])),
        Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
        ok = zev_tool_files:write(filename:join(App, "test/optional_install_tests.erl"),
            zev_tool_files:read(filename:join(Root, "scripts/fixtures/optional_install_tests.erl"))),
        run(["bin/zev", "test"], App, Env),
        Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
        zev_data_onboarding:check(Root, App, Cli, Env),
        Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
        ct:pal("Optional installation passed: exact documentation snippets, coherent dependencies, "
            "sessions/CSRF, CORS, and SQLite.")
    end).

run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env).
