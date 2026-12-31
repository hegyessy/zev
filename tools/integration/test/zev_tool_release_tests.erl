-module(zev_tool_release_tests).
-include_lib("eunit/include/eunit.hrl").

call_parses_stdout_with_control_environment_test() -> with_launcher(fun(Launcher, Work, Env) ->
    %% stderr noise must not reach the parsed term; control settings win.
    Caller = [{"USE_NODETOOL", "1"}, {"RELX_RPC_TIMEOUT", "60"} | Env],
    ?assertEqual({"5", "unset"}, zev_tool_release:call([Launcher, "env"], Work, Caller))
end).

environment_removes_release_overrides_test() ->
    Env = zev_tool_release:environment([{"VMARGS_PATH", "wrong"}, {"RELX_COOKIE", "wrong"},
        {"RELX_CONFIG_PATH", "wrong"}, {"ZEV_TEST_VALUE", "preserved"}]),
    ?assertEqual({0, <<"unset|unset|unset|preserved">>}, zev_tool_process:run(
        ["/bin/sh", "-c", "printf '%s|%s|%s|%s' \"${VMARGS_PATH-unset}\" "
         "\"${RELX_COOKIE-unset}\" \"${RELX_CONFIG_PATH-unset}\" \"$ZEV_TEST_VALUE\""],
        #{cwd => "/tmp", env => Env}, 3000)).

call_requires_success_test() -> with_launcher(fun(Launcher, Work, Env) ->
    ?assertError({release_command_failed, _, #{status := 1}},
        zev_tool_release:call([Launcher, "fail"], Work, Env))
end).

call_reports_unparsed_output_test() -> with_launcher(fun(Launcher, Work, Env) ->
    ?assertError({release_output_invalid, [Launcher, "garbage"],
            #{status := 0, stdout := <<"Node is not {running\n">>, stderr := <<"diagnostic\n">>}},
        zev_tool_release:call([Launcher, "garbage"], Work, Env))
end).

identity_checks_node_and_os_pid_test() -> with_launcher(fun(Launcher, Work, Env) ->
    Server = serve(Launcher, Work, Env),
    %% A process the RPC does not reach, as with a node-name collision.
    Other = zev_tool_process:start(["/bin/sh", "-c", "sleep 30"], #{cwd => Work}),
    try
        ?assertEqual(ok, zev_tool_release:identity(Launcher, Work, Env, Server, "fake")),
        ?assertError({badmatch, 'fake@localhost'},
            zev_tool_release:identity(Launcher, Work, Env, Server, "other")),
        ?assertError({badmatch, _}, zev_tool_release:identity(Launcher, Work, Env, Other, "fake"))
    after zev_tool_process:stop(Other), zev_tool_process:stop(Server) end
end).

stop_finishes_after_server_exit_test() -> with_launcher(fun(Launcher, Work, Env) ->
    Server = serve(Launcher, Work, Env),
    try
        #{os_pid := OsPid} = zev_tool_process:snapshot(Server),
        %% The fake stop polls kill -0 like relx; an unreaped VM would hang it.
        ?assertEqual(ok, zev_tool_release:stop(Launcher, Work, Env, Server)),
        ?assertMatch(#{status := 0}, zev_tool_process:snapshot(Server)),
        ?assertMatch({1, _}, zev_tool_process:run(["/bin/kill", "-0", integer_to_list(OsPid)],
            #{cwd => Work}, 1000))
    after zev_tool_process:stop(Server) end
end).

stop_rejects_failed_stop_command_test() -> with_launcher(fun(Launcher, Work, Env) ->
    Server = serve(Launcher, Work, Env),
    try
        ?assertError({badmatch, #{status := 1}},
            zev_tool_release:stop(Launcher, Work, [{"STOP_MODE", "fail"} | Env], Server)),
        ?assertMatch(#{status := 0}, zev_tool_process:snapshot(Server))
    after zev_tool_process:stop(Server) end
end).

stop_rejects_server_left_running_test_() -> {timeout, 40, fun() -> with_launcher(fun(Launcher, Work, Env) ->
    Server = serve(Launcher, Work, Env),
    try
        ?assertError({process_timeout, #{status := running}},
            zev_tool_release:stop(Launcher, Work, [{"STOP_MODE", "hang"} | Env], Server)),
        %% The server stays the caller's to stop; the hung stop command is gone.
        ?assertMatch(#{status := running}, zev_tool_process:snapshot(Server)),
        Stop = string:trim(zev_tool_files:read(proplists:get_value("PID_FILE", Env) ++ ".stop")),
        ?assertMatch({1, _}, zev_tool_process:run(["/bin/kill", "-0", binary_to_list(Stop)], #{cwd => Work}, 1000))
    after zev_tool_process:stop(Server) end
end) end}.

with_launcher(Test) -> zev_tool_files:temporary(fun(Work) ->
    Launcher = filename:join(Work, "bin/fake_release"),
    ok = zev_tool_files:write(Launcher, <<"#!/bin/sh\n"
        "case \"$1\" in\n"
        "  serve) echo $$ > \"$PID_FILE\"; trap 'exit 0' TERM; echo READY\n"
        "         while :; do sleep 0.1; done ;;\n"
        "  rpc) case \"$3\" in\n"
        "         node) echo \"'fake@localhost'\" ;;\n"
        "         getpid) printf '\"%s\"\\n' \"$(cat \"$PID_FILE\")\" ;;\n"
        "       esac ;;\n"
        "  env) echo 'compiler diagnostic' >&2\n"
        "       printf '{\"%s\", \"%s\"}\\n' \"${RELX_RPC_TIMEOUT-unset}\" \"${USE_NODETOOL-unset}\" ;;\n"
        "  fail) echo 'Node is not running!'; exit 1 ;;\n"
        "  garbage) echo 'Node is not {running'; echo diagnostic >&2 ;;\n"
        "  stop) if [ \"$STOP_MODE\" = hang ]; then echo $$ > \"$PID_FILE.stop\"; exec sleep 60; fi\n"
        "        Pid=$(cat \"$PID_FILE\"); kill -TERM \"$Pid\"\n"
        "        while kill -0 \"$Pid\" 2>/dev/null; do sleep 0.1; done\n"
        "        [ \"$STOP_MODE\" != fail ] ;;\n"
        "esac\n">>),
    ok = file:change_mode(Launcher, 8#755),
    Test(Launcher, Work, [{"PID_FILE", filename:join(Work, "release.pid")}])
end).

serve(Launcher, Work, Env) ->
    Server = zev_tool_process:start([Launcher, "serve"], #{cwd => Work, env => Env}),
    zev_tool_process:until(Server, fun(#{output := O}) -> binary:match(O, <<"READY">>) =/= nomatch end, 3000),
    Server.
