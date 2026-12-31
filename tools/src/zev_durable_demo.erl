%% Prepare and launch the exact standalone durable-session guide application.
-module(zev_durable_demo).
-export([prepare/3, packages/0, paths/1, runtime/3, terminal/3]).

packages() ->
    ["bbmustache", "cowboy", "cowlib", "ranch", "zev", "zev_channels", "zev_csrf", "zev_env", "zev_files",
     "zev_http", "zev_mustache", "zev_router", "zev_session", "zev_session_mnesia", "zev_view", "zev_web"].

prepare(Root, App, Checkouts) ->
    case file:read_link_info(App) of
        {error, enoent} -> ok;
        _ -> error({refusing_to_overwrite, App})
    end,
    Packages = [filename:join([Root, case lists:prefix("zev", Name) of
        true -> "apps"; false -> "_build/default/lib" end, Name]) || Name <- packages()],
    case Checkouts of
        true -> case lists:all(fun filelib:is_dir/1, Packages) of
            true -> ok;
            false -> error("Run rebar3 compile in the framework checkout first.")
        end;
        false -> ok
    end,
    [begin
        {ok, Bytes} = file:read_file(filename:join(Root, "docs/site/priv/docs/snippets/" ++ Sample ++ ".txt")),
        write(filename:join(App, Path), Bytes)
    end || {Sample, Path} <- [
        {"durable_sessions_app", "src/durable_preferences.erl"},
        {"durable_sessions_page", "src/durable_preferences_page.erl"},
        {"durable_sessions_manifest", "src/durable_preferences.app.src"},
        {"durable_sessions_dependencies", "rebar.config"},
        {"durable_sessions_sys_config", "config/sys.config"}]],
    write(filename:join(App, ".gitignore"), <<"_build/\n_checkouts/\ndata/\nerl_crash.dump\n">>),
    case Checkouts of
        true ->
            ok = file:make_dir(filename:join(App, "_checkouts")),
            [ok = file:make_symlink(Path, filename:join([App, "_checkouts", filename:basename(Path)])) || Path <- Packages];
        false -> ok
    end,
    ok.

paths(App) ->
    case lists:sort(filelib:wildcard(filename:join(App, "_build/default/**/ebin"))) of
        [] -> error({compile_demo_first, App});
        Paths -> Paths
    end.

runtime(App, Action, Interactive) ->
    Base = ["erl", "-config", "config/sys", "-pa" | paths(App)],
    Flags = case Interactive of true -> []; false -> ["-noshell"] end,
    Expression = case Action of
        install -> "ok = zev_session_mnesia:install(#{table => preference_sessions}), halt(0)";
        serve -> "{ok, _} = application:ensure_all_started(durable_preferences)" ++
            case Interactive of true -> ""; false -> ", timer:sleep(infinity)" end
    end,
    Base ++ Flags ++ ["-eval", Expression ++ "."].

%% Keep the user's actual terminal, as the framework CLI does for rebar shell.
terminal([Program | Args], Cwd, Env) ->
    Exe = case os:find_executable(Program) of false -> error({missing_executable, Program}); Path -> Path end,
    Port = open_port({spawn_executable, Exe}, [exit_status, nouse_stdio, {args, Args}, {cd, Cwd}, {env, Env}]),
    receive {Port, {exit_status, Status}} -> Status end.

write(Path, Bytes) -> ok = filelib:ensure_dir(Path), ok = file:write_file(Path, Bytes).
