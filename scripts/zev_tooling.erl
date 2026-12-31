%% Bootstrap the private tooling project, keeping command stdout machine-readable.
-module(zev_tooling).
-export([load/2, load/3, scenario/3, suite/3, suite/4, complete/0]).

%% The CLI scenarios share flags, bootstrap, disposable config, and CT logs.
scenario(Root, _Suite, ["--unit"]) -> load(Root, "tools/integration", ["eunit"]);
scenario(Root, Suite, Args) ->
    Command = case Args of
        [] -> undefined;
        ["--command", Path] -> filename:absname(Path);
        _ -> error("Usage: --unit or --command PATH (or no arguments)")
    end,
    suite(Root, Suite, [{command, Command}]).

suite(Root, Suite, Settings) -> suite(Root, Suite, Settings, []).

suite(Root, Suite, Settings, Args) ->
    load(Root, "tools/integration", ["compile"]),
    zev_tool_files:temporary(fun(Work) ->
        Config = filename:join(Work, "scenario.config"),
        ok = file:write_file(Config, [io_lib:format("~tp.~n", [Term]) || Term <- [{root, Root} | Settings]]),
        load(Root, "tools/integration", ["ct", "--suite", Suite, "--config", Config | Args])
    end),
    complete().

%% Only the direct release check receives this token. Nested scripts and
%% rebar3 tests cannot accidentally report completion for their caller.
complete() ->
    case os:getenv("ZEV_RELEASE_CHECK") of
        false -> ok;
        Token -> io:format("~nZEV_RELEASE_COMPLETE ~s~n", [Token])
    end.

load(Root, Args) -> load(Root, "tools", Args).

load(Root, Project, Args) ->
    Tools = filename:join(Root, Project),
    case os:getenv("ZEV_RELEASE_LIB") of
        false ->
            Program = case os:find_executable("rebar3") of
                false -> error("rebar3 is required on PATH");
                Exe -> Exe
            end,
            Port = open_port({spawn_executable, Program}, [binary, exit_status, stderr_to_stdout,
                {cd, Tools}, {args, Args}]),
            build(Port);
        Lib ->
            %% During a release the parent's process manager is already built.
            code:add_paths(filelib:wildcard(filename:join(Lib, "*/ebin"))),
            zev_release_runner:rebar(Tools, Args)
    end,
    code:add_paths(filelib:wildcard(filename:join(Tools, "_build/default/lib/*/ebin"))).

build(Port) ->
    receive
        {Port, {data, Bytes}} -> io:put_chars(standard_error, Bytes), build(Port);
        {Port, {exit_status, 0}} -> ok;
        {Port, {exit_status, Status}} -> error({tooling_build_failed, Status})
    end.
