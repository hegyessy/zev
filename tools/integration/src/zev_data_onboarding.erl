%% Exercise the standalone database guide inside a generated optional_app,
%% using the dependencies zev_optional_install already configured.
-module(zev_data_onboarding).
-export([check/4]).

-define(CREATE, "#{database := File, models := Models} = optional_app_db:options(), "
    "{ok, S} = zev_store:open(File, Models), "
    "{ok, #{id := 1}} = zev_store:create(S, optional_app_member, #{name => <<\"Saved Reader\">>}), "
    "ok = zev_store:close(S)").

check(Root, App, Cli, Env) ->
    Client = zev_tool_http:open(zev_data_onboarding),
    Port = zev_tool_http:free_port(),
    try
        guide(Root, App, Cli, Env),
        development(Root, App, Cli, Env, Client, Port),
        release(App, Cli, Env, Client, Port),
        dev_server(Cli, App, Env, Client, Port, "Tests or release setup affected development data"),
        ct:pal("Onboarding passed: guide snippets, explicit setup, startup diagnostics, "
            "subdirectory/restart, isolated tests, release RPC/stop in foreground and console, "
            "unrelated node isolation, and persisted data after release restart.")
    after zev_tool_http:close(Client) end.

guide(Root, App, Cli, Env) ->
    ok = zev_tool_files:write(filename:join(App, "src/optional_app_member.erl"), sample(Root, "member")),
    ok = zev_tool_files:write(filename:join(App, "src/optional_app_db.erl"), sample(Root, "module")),
    %% Keep the generated home page. Add a probe that reads the first saved member.
    Source = filename:join(App, "src/optional_app.erl"),
    [Routes, _Generated] = binary:split(zev_tool_files:read(Source), ~"config() ->", [global]),
    ok = zev_tool_files:write(Source, [Routes, sample(Root, "middleware"), "\n"]),
    ok = zev_tool_files:replace(Source, ~"-export([routes/0, config/0]).",
        ~"-export([routes/0, config/0, database/0, children/0])."),
    ok = zev_tool_files:replace(Source, ~B|{get, <<"/">>|,
        ~"""
        {get, ~"/saved", fun(#{store := Store}) ->
                    {ok, #{name := Name}} = zev_store:get(Store, optional_app_member, 1),
                    zev_http:text(Name) end},
                {get, ~"/"
        """),
    run([Cli, "build"], App, Env).

development(Root, App, Cli, Env, Client, Port) ->
    %% A missing schema is visible before creating any files. The supervisor
    %% starts independently but requests cannot borrow an unprepared store.
    File = filename:join(App, "data/development.sqlite3"),
    {_, _} = binary:match(run([Cli, "db", "status", "--offline"], App, Env), ~"Pending changes"),
    false = filelib:is_file(File),
    Missing = start([Cli, "server", "--port", integer_to_list(Port), "--no-reload"], App, Env),
    try
        Url = "http://127.0.0.1:" ++ integer_to_list(Port) ++ "/saved",
        zev_tool_process:until(Missing, fun(_) ->
            case zev_tool_http:request(Client, get, {Url, [{"connection", "close"}]}, []) of
                {ok, {{_, 503, _}, _, _}} -> true;
                _ -> false
            end
        end, 90000),
        quit(Missing)
    after zev_tool_process:stop(Missing) end,
    run([Cli, "db", "setup", "--offline"], App, Env),
    {_, _} = binary:match(run([Cli, "db", "status", "--offline"], App, Env), ~"Schema is up to date."),
    true = filelib:is_file(File),
    shell(["rebar3", "shell", "--apps", "zev_sqlite"], [~"zev_sqlite"], App, Env, ?CREATE),
    [dev_server(Cli, Cwd, Env, Client, Port, "Development restart/subdirectory lost the configured store") ||
        Cwd <- [App, filename:join(App, "src")]],
    ok = zev_tool_files:write(filename:join(App, "test/optional_app_home_page_tests.erl"),
        zev_tool_files:read(filename:join(Root, "scripts/fixtures/onboarding_page_tests.erl"))),
    run([Cli, "test"], App, Env).

%% A release uses a different node identity and an absolute, separate store.
%% Exercise the generated, packaged VM arguments without a name override, and
%% verify the OS process before writing or stopping, so a node-name collision
%% cannot cause these commands to operate on a developer-owned release.
release(App, Cli, Env, Client, Port) ->
    File = filename:join(App, "release-data.sqlite3"),
    GuardName = "zev_guard_" ++ binary_to_list(binary:encode_hex(rand:bytes(6), lowercase)),
    GuardArgs = filename:join(App, "guard.vm.args"),
    ok = zev_tool_files:write(GuardArgs, zev_tool_files:read(filename:join(App, "config/vm.args"))),
    ok = zev_tool_files:replace(GuardArgs, <<"-sname optional_app@localhost\n">>,
        ["-sname ", GuardName, "@localhost\n"]),
    Unset = zev_tool_release:environment(Env),
    ReleaseEnv = lists:keystore("ZEV_DATABASE", 1, Unset, {"ZEV_DATABASE", File}),
    GuardEnv = lists:keystore("VMARGS_PATH", 1, ReleaseEnv, {"VMARGS_PATH", GuardArgs}),
    run([Cli, "release"], App, Env),
    Release = filename:join(App, "_build/prod/rel/optional_app"),
    Launcher = filename:join(Release, "bin/optional_app"),
    %% The release must ship the default control client.
    [_] = filelib:wildcard("erts-*/bin/erl_call", Release),
    run([Cli, "db", "setup", "--release", Launcher, "--offline"], App, ReleaseEnv),
    {_, _} = binary:match(run([Cli, "db", "status", "--release", Launcher, "--offline"],
        App, ReleaseEnv), ~"Schema is up to date."),
    true = filelib:is_file(File),
    shell([Launcher, "console_clean"], [], App, ReleaseEnv,
        "ok = code:add_paths(filelib:wildcard(\"lib/*/ebin\")), "
        "{ok, _} = application:ensure_all_started(zev_sqlite), " ?CREATE),
    Guard = start([Launcher, "console_clean"], App, GuardEnv),
    try
        output(Guard, <<"Eshell">>),
        ok = zev_tool_release:identity(Launcher, App, GuardEnv, Guard, GuardName),
        Restart = fun({Mode, Expected, Changed}) ->
            Server = start([Launcher, Mode], App, [{"PORT", integer_to_list(Port)} | ReleaseEnv]),
            try
                serving(Server, Client, Port, Expected, "Packaged release lost its explicitly configured store"),
                ok = zev_tool_release:identity(Launcher, App, ReleaseEnv, Server, "optional_app"),
                case Changed of
                    undefined -> ok;
                    _ ->
                        %% Acknowledge a write in the live release, then verify it
                        %% through HTTP now and after the next controlled restart.
                        ok = zev_tool_release:call([Launcher, "eval", update(Changed)], App, ReleaseEnv),
                        Changed = saved(Client, Port)
                end,
                ok = zev_tool_release:stop(Launcher, App, ReleaseEnv, Server),
                <<>> = saved(Client, Port),
                #{status := running} = zev_tool_process:snapshot(Guard),
                ok = zev_tool_release:identity(Launcher, App, GuardEnv, Guard, GuardName)
            after zev_tool_process:stop(Server) end
        end,
        lists:foreach(Restart, [{"foreground", <<"Saved Reader">>, <<"Foreground Reader">>},
            {"console", <<"Foreground Reader">>, <<"Console Reader">>},
            {"foreground", <<"Console Reader">>, undefined}]),
        quit(Guard)
    after zev_tool_process:stop(Guard) end.

update(Name) ->
    "zev_pool:run(optional_app_db, fun(Store) -> "
    "{ok, Row} = zev_store:get(Store, optional_app_member, 1), "
    "{ok, _} = zev_store:update(Store, Row, #{name => <<\"" ++ binary_to_list(Name) ++
    "\">>}), ok end).".

dev_server(Cli, Cwd, Env, Client, Port, Description) ->
    Server = start([Cli, "server", "--port", integer_to_list(Port), "--no-reload"], Cwd, Env),
    try
        serving(Server, Client, Port, <<"Saved Reader">>, Description),
        quit(Server)
    after zev_tool_process:stop(Server) end.

shell(Command, Apps, Cwd, Env, Expression) ->
    zev_tool_shell:run(Command, Apps, Cwd, Env, Expression).

sample(Root, Name) ->
    Path = filename:join(Root, "docs/site/priv/docs/snippets/database_setup_" ++ Name ++ ".txt"),
    string:trim(binary:replace(zev_tool_files:read(Path), <<"your_app">>, <<"optional_app">>, [global])).

start(Command, Cwd, Env) -> zev_tool_process:start(Command, #{cwd => Cwd, env => Env, pty => true}).

output(Process, Pattern) ->
    zev_tool_process:output(Process, Pattern, 90000).

serving(Process, Client, Port, Expected, Description) ->
    try zev_tool_process:until(Process, fun(_) -> saved(Client, Port) =:= Expected end, 90000)
    catch error:Reason -> error({Description, Reason}) end.

quit(Process) ->
    zev_tool_process:quit(Process).

%% Close each connection so a restarted server is never probed through a stale one.
saved(Client, Port) ->
    Url = "http://127.0.0.1:" ++ integer_to_list(Port) ++ "/saved",
    zev_tool_http:get(Client, Url).

run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env).
