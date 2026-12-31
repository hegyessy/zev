%% Drive a real relx launcher's erl_call control commands.
-module(zev_tool_release).
-export([call/3, identity/5, stop/4, environment/1]).

%% A disposable release uses its packaged VM arguments and sys.config. Add
%% any intentional config or guard-node override after removing inherited ones.
environment(Env) ->
    lists:foldl(fun(Name, E) -> lists:keystore(Name, 1, E, {Name, false}) end, Env,
        ["RELX_COOKIE", "ERL_FLAGS", "ERL_AFLAGS", "ERL_ZFLAGS", "ERL_DIST_PORT",
         "RELX_REPLACE_OS_VARS", "RELX_OUT_FILE_PATH", "RELX_MULTI_NODE",
         "RELX_CONFIG_PATH", "VMARGS_PATH"]).

%% Bounded control calls; stdout alone holds the result term.
call(Command, Cwd, Env) ->
    case zev_tool_process:capture(Command, #{cwd => Cwd, env => control(Env)}, 20000) of
        #{status := 0, stdout := Stdout} = Result ->
            try
                {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Stdout) ++ "."),
                {ok, Term} = erl_parse:parse_term(Tokens),
                Term
            catch error:_ -> error({release_output_invalid, Command, Result})
            end;
        Result -> error({release_command_failed, Command, Result})
    end.

%% Check before writing or stopping, so a node-name collision cannot reach
%% another release: the node must answer from the OS process we started.
identity(Launcher, Cwd, Env, Process, Name) ->
    Node = list_to_atom(Name ++ "@localhost"),
    Node = call([Launcher, "rpc", "erlang", "node"], Cwd, Env),
    #{os_pid := OsPid} = zev_tool_process:snapshot(Process),
    Pid = integer_to_list(OsPid),
    Pid = call([Launcher, "rpc", "os", "getpid"], Cwd, Env),
    ok.

%% relx's stop polls kill -0 until the VM is gone. erlexec reaps the server
%% when it exits, so the poll can finish; wait for the server first so a VM
%% that ignores stop is reported as such.
stop(Launcher, Cwd, Env, Server) ->
    Stop = zev_tool_process:start([Launcher, "stop"], #{cwd => Cwd, env => control(Env)}),
    try
        #{status := 0} = zev_tool_process:until(Server, fun exited/1, 20000),
        #{status := 0} = zev_tool_process:until(Stop, fun exited/1, 15000),
        ok
    after zev_tool_process:stop(Stop) end.

control(Env) ->
    [{"RELX_RPC_TIMEOUT", "5"}, {"USE_NODETOOL", false} |
     [Pair || {Name, _} = Pair <- Env, Name =/= "RELX_RPC_TIMEOUT", Name =/= "USE_NODETOOL"]].

exited(#{status := Status}) -> Status =/= running.
