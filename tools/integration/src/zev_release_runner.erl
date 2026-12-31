%% Run one release check. A zero exit alone is ambiguous on Erlang/OTP.
-module(zev_release_runner).
-moduledoc false.
-export([run/4, rebar/2]).

-doc false.
run(Root, Name, Args, Options) ->
    Directory = os:getenv("RELEASE_LOG_DIR", maps:get(log_dir, Options, filename:join(Root, "_build/release-logs"))),
    Log = filename:join(Directory, Name ++ ".log"),
    io:format("~ts log: ~ts~n", [Name, Log]),
    try
        ok = filelib:ensure_dir(Log),
        {ok, Device} = file:open(Log, [write, binary]),
        try
            Command = [unicode:characters_to_list(A) || A <- Args],
            Cwd = maps:get(cwd, Options, Root),
            execute(Command, Options#{cwd => Cwd, log => Device},
                maps:get(timeout, Options, budget(Name)))
        after ok = file:close(Device) end
    catch
        error:{process_timeout, _} -> fail(Name, "timed out", Log);
        error:missing_completion -> fail(Name, "exited without confirming completion", Log);
        _:Reason -> fail(Name, io_lib:format("failed (~tp)", [Reason]), Log)
    end.

%% Called from scripts/zev_tooling.erl in the escript's VM. Its parent
%% owns the deadline. Own the nested rebar3 process too, so it cannot
%% outlive an interrupted escript in a separate OS process group.
-doc false.
rebar(Tools, Args) ->
    Env = [{"ZEV_RELEASE_CHECK", false}, {"ZEV_RELEASE_LIB", false}],
    execute(["rebar3" | Args], #{cwd => Tools, env => Env, log => standard_error}, infinity).

execute(Command, Options, Timeout) ->
    {Check, Env, Pattern} = check(Command, maps:get(env, Options, []), Options),
    case zev_tool_process:run(Check, Options#{env => Env}, Timeout) of
        {0, Tail} ->
            %% rebar3 can emit a trailing color reset on the next line.
            Plain = re:replace(Tail, ~B"\x1b\[[0-9;]*m", <<>>, [global, {return, binary}]),
            case re:run(Plain, Pattern, [{capture, none}]) of
                match -> ok;
                nomatch -> error(missing_completion)
            end;
        {Status, Tail} ->
            io:put_chars(standard_error, Tail),
            error({check_failed, Status})
    end.

fail(Name, Reason, Log) ->
    error({release, unicode:characters_to_binary([Name, " ", Reason, ". See ", Log])}).

%% Allow five minutes for setup and shutdown around Common Test's timetraps.
budget("distribution") -> timer:minutes(65);
budget("distribution-published") -> timer:minutes(65);
budget(_) -> timer:minutes(35).

%% Each escript acknowledges this invocation only after its final operation.
%% For external tools require their own final result, never an earlier log.
check(["escript" | _] = Cmd, Env, _) ->
    Token = binary:encode_hex(crypto:strong_rand_bytes(16)),
    Lib = filename:absname(filename:dirname(code:lib_dir(zev_integration_tools))),
    {Cmd, [{"ZEV_RELEASE_CHECK", binary_to_list(Token)}, {"ZEV_RELEASE_LIB", Lib} | Env],
        <<"\nZEV_RELEASE_COMPLETE ", Token/binary, "\\s*\\z">>};
check(["rebar3", Task | _] = Cmd, Env, _) when Task =:= "eunit"; Task =:= "ct" ->
    {Cmd, Env, ~B"(^|\n) *(Test|2 tests|All [1-9][0-9]* tests?) passed\.\s*\z"};
%% rebar3 executes version only after the compilation succeeds.
check(["rebar3" | Args], Env, _) ->
    Profile = case Args of ["compile"] -> []; ["as", "test", "compile"] -> ["as", "test"] end,
    {["rebar3" | Profile] ++ ["do", "compile,", "version"], Env,
        ~B"(^|\n)rebar [0-9].* on Erlang/OTP [0-9].*\s*\z"};
check(["deno", "test" | _] = Cmd, Env, _) ->
    {Cmd, Env, ~B"(^|\n)ok \| [1-9][0-9]* passed \| 0 failed \([^)]+\)\s*\z"};
check(["ruby", "-c" | _] = Cmd, Env, _) ->
    {Cmd, Env, ~B"(^|\n)Syntax OK\s*\z"};
check(["brew", "style" | _] = Cmd, Env, _) ->
    {Cmd, Env, ~B"(^|\n)1 file inspected, no offenses detected\s*\z"};
check(["brew", Action | _] = Cmd, Env, _) when Action =:= "install"; Action =:= "reinstall" ->
    {Cmd, Env, ~B"/Cellar/zev/[^/:\n]+: [1-9][0-9,]* files,"};
check(["brew", "test" | _] = Cmd, Env, _) ->
    {Cmd, Env, ~B"zev: Reported by this app's pinned CLI .*brew_sample/bin/zev\)"};
check(Cmd, Env, #{completion := Pattern}) ->
    {Cmd, Env, Pattern}.
