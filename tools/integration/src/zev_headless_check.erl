%% A standalone generated app, with a worker that proves OTP shutdown completed.
-module(zev_headless_check).
-export([check/1]).

check(Root) ->
    zev_tool_files:temporary(fun(Work) ->
        Env = zev_tool_guide:fixture(Root, Work, "Headless CLI Test"),
        run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", "consumer_app"], Work, Env),
        check(Root, filename:join(Work, "consumer_app"), Work, Env)
    end).

check(Root, App, Work, Env) ->
    Name = "consumer_app",
    Source = filename:join(App, "src/" ++ Name ++ ".erl"),
    Original = zev_tool_files:read(Source),
    ok = zev_tool_files:write(Source, [Original,
        "\nchildren() -> [#{id => shutdown_probe, start => {shutdown_probe, start_link, []}}].\n"]),
    ok = zev_tool_files:replace(Source, <<"-export([routes/0, config/0]).">>,
        <<"-export([routes/0, config/0, children/0]).">>),
    Probe = filename:join(App, "src/shutdown_probe.erl"),
    ok = zev_tool_files:write(Probe, probe()),
    ok = zev_tool_files:write(filename:join(App, "config/sys.config"),
        ~"[{consumer_app, [{headless_config, true}]}].\n"),
    ok = zev_tool_files:replace(filename:join(App, "rebar.config"),
        ~"{shell, [{apps, [consumer_app]}]}",
        ~"{shell, [{apps, [consumer_app]}, {config, \"config/sys.config\"}]}"),
    Bundle = filename:join(Work, "headless installed cli"),
    run([zev_tool_registry:source(Root, Env, "scripts/package_cli.sh"), Bundle], Work, Env),
    Installed = filename:join(Bundle, "bin/zev"),
    Local = filename:join(App, "bin/zev"),
    Client = zev_tool_http:open(zev_headless_check),
    try
        cancel_build(Local, App, Work, Env),
        [server(Cli, App, Env, Client, Flags, Signal) || {Cli, Flags, Signal} <- [
            {Local, [], sigterm}, {Installed, [], sigint},
            {Installed, ["--no-browser-reload"], sigterm},
            {Local, ["--no-reload"], sigterm},
            {Local, [], ctrl_c},
            {Installed, ["--no-reload"], ctrl_c}]],
        background(Root, Installed, App, Work, Env, Client),
        %% The installed wrapper must also support pre-existing escript launchers.
        Wrapper = zev_tool_files:read(Local),
        ok = zev_tool_files:write(Local, zev_tool_files:read(Local ++ ".escript")),
        try server(Installed, App, Env, Client, ["--no-reload"], sigterm)
        after ok = zev_tool_files:write(Local, Wrapper) end,
        invalid_configuration(Installed, App, Source, Env),
        ok = zev_tool_files:write(Probe, ~"invalid Erlang.\n"),
        {Status, _} = zev_tool_process:run([Installed, "server", "--no-shell"],
            #{cwd => App, env => Env}, 60000),
        true = is_integer(Status) andalso Status =/= 0,
        ct:pal("Headless servers passed: project/installed/legacy launchers, closed stdin, "
            "port 0, HTTP, template/code reload, browser hook, Ctrl-C/SIGINT/SIGTERM, "
            "OTP worker shutdown, startup cancellation, documented background commands, "
            "sys.config, bind failure, readable invalid configuration and compile failure.")
    after
        zev_tool_http:close(Client),
        ok = zev_tool_files:write(Source, Original),
        ok = file:delete(Probe)
    end.

invalid_configuration(Cli, App, Source, Env) ->
    Original = zev_tool_files:read(Source),
    try
        ok = zev_tool_files:replace(Source, ~"views =>",
            ~"static => #{prefix => <<\"/\">>}, views =>"),
        {Status, Output} = zev_tool_process:run([Cli, "server", "--no-shell"],
            #{cwd => App, env => Env}, 60000),
        true = is_integer(Status) andalso Status =/= 0,
        [true = contains(Output, Text) || Text <- [
            ~"Ze'ev could not start: a configuration value is invalid.",
            ~"Configuration key static.prefix", ~"Expected: a path prefix",
            ~"Replace the value", ~"configuration.mustache"]],
        false = contains(Output, ~"unexpected exception"),
        false = filelib:is_file(filename:join(App, "erl_crash.dump"))
    after ok = zev_tool_files:write(Source, Original) end.

cancel_build(Cli, App, Work, Env) ->
    Bin = filename:join(Work, "slow compiler"),
    Compiler = filename:join(Bin, "rebar3"),
    ok = zev_tool_files:write(Compiler, ~"""
        #!/usr/bin/env escript
        main(_) ->
            io:format("compiler pid=~s~n", [os:getpid()]),
            receive after 60000 -> halt(1) end.

        """),
    ok = file:change_mode(Compiler, 8#755),
    Server = guarded([Cli, "server", "--no-shell"],
        #{cwd => App, env => [{"PATH", Bin ++ ":" ++ os:getenv("PATH")} | Env]}),
    try
        #{output := Output} = zev_tool_process:output(Server, ~B"compiler pid=[0-9]+", 10000),
        {match, [Pid]} = re:run(Output, ~B"compiler pid=([0-9]+)", [{capture, [1], binary}]),
        signal_guarded(Server, "TERM", App),
        guard_exit(Server),
        gone(Pid, App),
        release_guard(Server)
    after zev_tool_process:stop(Server) end.

background(Root, Cli, App, Work, Env, Client) ->
    Snippet = zev_tool_files:read(filename:join(Root, "docs/site/priv/docs/snippets/cli_headless.txt")),
    Continue = filename:join(Work, "background.continue"),
    Marker = filename:join(Work, "background.stopped"),
    %% Run the displayed commands, pausing at their comment until HTTP is ready.
    Script = binary:replace(Snippet, ~"# Open the address printed by the server. When finished:",
        ~"while [ ! -f \"$CONTINUE\" ]; do sleep 0.1; done"),
    File = filename:join(Work, "background.sh"),
    ok = zev_tool_files:write(File, Script),
    Server = zev_tool_process:start(["/bin/sh", File], #{cwd => App, env => [
        {"PATH", filename:dirname(Cli) ++ ":" ++ os:getenv("PATH")},
        {"SHUTDOWN_MARKER", Marker}, {"CONTINUE", Continue} | Env]}),
    try
        #{output := Output} = zev_tool_process:output(Server, ~"press Ctrl-C to stop", 60000),
        {match, [Url]} = re:run(Output, ~B"ready at (http://127\.0\.0\.1:[0-9]+)", [{capture, [1], list}]),
        true = contains(zev_tool_http:get(Client, Url ++ "/"), ~"Welcome to consumer_app"),
        ok = zev_tool_files:write(Continue, <<>>),
        #{status := 0} = zev_tool_process:until(Server, fun(#{status := S}) -> S =/= running end, 15000),
        ~"stopped" = zev_tool_files:read(Marker)
    after zev_tool_process:stop(Server) end.

server(Cli, App, Env, Client, Flags, Signal) ->
    Marker = filename:join(App, "shutdown.done"),
    _ = file:delete(Marker),
    Command = [Cli, "server", "--no-shell", "--port", "0" | Flags],
    ProcessOptions = #{cwd => filename:join(App, "src"),
        env => [{"SHUTDOWN_MARKER", Marker} | Env]},
    Server = case Signal of
        sigterm -> guarded(Command, ProcessOptions);
        _ -> zev_tool_process:start(Command, ProcessOptions#{pty => Signal =:= ctrl_c})
    end,
    Template = filename:join(App, "priv/views/home.mustache"),
    Original = zev_tool_files:read(Template),
    Page = filename:join(App, "src/consumer_app_home_page.erl"),
    OriginalPage = zev_tool_files:read(Page),
    try
        %% guarded/2 gives the launcher /dev/null, retaining only its guard's stdin.
        case Signal of sigint -> ok = zev_tool_process:send(Server, eof); _ -> ok end,
        Stream = case Signal of ctrl_c -> output; _ -> stdout end,
        Ready = zev_tool_process:until(Server, fun(State) ->
            Bytes = maps:get(Stream, State),
            contains(Bytes, ~"press Ctrl-C to stop") andalso contains(Bytes, ~"ready at http://")
        end, 60000),
        Output = maps:get(Stream, Ready),
        {match, [Url]} = re:run(Output, ~B"ready at (http://127\.0\.0\.1:[0-9]+)", [{capture, [1], binary}]),
        {match, [Pid]} = re:run(Output, ~B"probe pid=([0-9]+)", [{capture, [1], binary}]),
        Base = binary_to_list(Url),
        Html = zev_tool_http:get(Client, Base ++ "/"),
        true = contains(Html, ~"Welcome to consumer_app"),
        Watching = not lists:member("--no-reload", Flags),
        Browser = Watching andalso not lists:member("--no-browser-reload", Flags),
        Browser = contains(Html, ~"/_zev/dev/"),
        case Flags of
            [] ->
                ok = zev_tool_files:write(Template, [Original, "<p>headless reload</p>"]),
                serving(Server, Client, Base, ~"headless reload"),
                ok = zev_tool_files:write(Page, binary:replace(OriginalPage,
                    ~"Welcome to consumer_app", ~"Headless code reloaded", [global])),
                serving(Server, Client, Base, ~"Headless code reloaded"),
                %% A reload stops the old worker; require another stop at exit.
                _ = file:delete(Marker);
            _ -> ok
        end,
        {match, [Port]} = re:run(Url, ~B":([0-9]+)$", [{capture, [1], list}]),
        {Failed, _} = zev_tool_process:run([Cli, "server", "--no-shell", "--no-reload", "--port", Port],
            #{cwd => App, env => Env}, 60000),
        true = is_integer(Failed) andalso Failed =/= 0,
        case Signal of
            sigterm -> signal_guarded(Server, "TERM", App), guard_exit(Server);
            _ ->
                ok = case Signal of
                    ctrl_c -> zev_tool_process:send(Server, <<3>>);
                    sigint -> zev_tool_process:signal(Server, sigint)
                end,
                #{status := 0} = zev_tool_process:until(Server, fun(#{status := S}) -> S =/= running end, 15000)
        end,
        ~"stopped" = zev_tool_files:read(Marker),
        false = filelib:is_file(filename:join(App, "erl_crash.dump")),
        case Signal of sigterm -> gone(Pid, App), release_guard(Server); _ -> ok end
    after
        zev_tool_process:stop(Server),
        ok = zev_tool_files:write(Template, Original),
        ok = zev_tool_files:write(Page, OriginalPage)
    end.

%% Hold the managed process open after the launcher exits. This prevents the
%% harness's process-group cleanup from hiding a leaked server or compiler.
guarded(Command, Options) ->
    zev_tool_process:start(["/bin/sh", "-c", """
        "$@" </dev/null &
        child=$!
        printf 'HEADLESS_OWNER_PID=%s\n' "$child"
        wait "$child"
        result=$?
        printf '\nHEADLESS_EXIT=%s\n' "$result"
        read release
        exit "$result"
        """, "headless-guard" | Command], Options).

signal_guarded(Server, Signal, App) ->
    #{output := Output} = zev_tool_process:snapshot(Server),
    {match, [Pid]} = re:run(Output, ~B"HEADLESS_OWNER_PID=([0-9]+)", [{capture, [1], list}]),
    {0, _} = zev_tool_process:run(["/bin/kill", "-" ++ Signal, Pid], #{cwd => App}, 5000),
    ok.

guard_exit(Server) ->
    #{status := running} = zev_tool_process:output(Server, ~B"\nHEADLESS_EXIT=0\r?\n", 15000).

release_guard(Server) ->
    ok = zev_tool_process:send(Server, ~"\n"),
    #{status := 0} = zev_tool_process:until(Server, fun(#{status := S}) -> S =/= running end, 5000).

gone(Pid, App) -> gone(Pid, App, erlang:monotonic_time(millisecond) + 5000).
gone(Pid, App, Deadline) ->
    {Status, _} = zev_tool_process:run(["/bin/kill", "-0", binary_to_list(Pid)], #{cwd => App}, 5000),
    case Status of
        0 ->
            true = erlang:monotonic_time(millisecond) < Deadline,
            timer:sleep(50), gone(Pid, App, Deadline);
        _ -> ok
    end.

serving(Server, Client, Base, Text) ->
    zev_tool_process:until(Server, fun(_) -> contains(zev_tool_http:get(Client, Base ++ "/"), Text) end, 60000).
contains(Bytes, Text) -> binary:match(Bytes, Text) =/= nomatch.
run(Command, Cwd, Env) -> zev_tool_distribution:run(Command, Cwd, Env).

probe() ->
    ~"""
    -module(shutdown_probe).
    -behaviour(gen_server).
    -export([start_link/0, init/1, handle_call/3, handle_cast/2, terminate/2]).
    start_link() -> gen_server:start_link(?MODULE, [], []).
    init([]) ->
        process_flag(trap_exit, true),
        {ok, true} = application:get_env(consumer_app, headless_config),
        io:format("probe pid=~s~n", [os:getpid()]),
        {ok, os:getenv("SHUTDOWN_MARKER")}.
    handle_call(_, _, State) -> {reply, ok, State}.
    handle_cast(_, State) -> {noreply, State}.
    terminate(_, false) -> ok;
    terminate(_, Marker) -> ok = file:write_file(Marker, ~"stopped").

    """.
