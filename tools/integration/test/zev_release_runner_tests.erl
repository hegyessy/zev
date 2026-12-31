-module(zev_release_runner_tests).
-include_lib("eunit/include/eunit.hrl").

%% Simulate the real OTP shutdown defect. The process deliberately translates
%% each signal to status zero, leaving the runner to detect an unfinished check.
interrupted_test_() ->
    [{Signal, {timeout, 15, fun() -> interrupted(Signal) end}} || Signal <- ["INT", "TERM"]].

interrupted(Signal) ->
    fixture(fun(Root, Log) ->
        Script = "trap 'exit 0' INT TERM; echo $$; sleep 30 & wait",
        Parent = self(),
        spawn_link(fun() ->
            Result = try run(Root, ["sh", "-c", Script], #{completion => ~"finished"}) of
                ok -> ok
            catch error:{release, Message} -> Message end,
            Parent ! {result, Result}
        end),
        Pid = wait_for_log(Log, 100),
        {0, _} = zev_tool_process:run(["/bin/kill", "-" ++ Signal, Pid], #{cwd => Root}, 2000),
        receive
            {result, Message} ->
                ?assertNotEqual(nomatch, binary:match(Message, ~"without confirming completion"))
        after 8000 -> error(process_did_not_stop) end,
        {Status, _} = zev_tool_process:run(["/bin/kill", "-0", Pid], #{cwd => Root}, 2000),
        ?assertNotEqual(0, Status)
    end).

wait_for_log(_, 0) -> error(no_live_log);
wait_for_log(Log, N) ->
    case file:read_file(Log) of
        {ok, Bytes} when byte_size(Bytes) > 0 -> binary_to_list(string:trim(Bytes));
        _ -> timer:sleep(25), wait_for_log(Log, N - 1)
    end.

escript_completion_test_() ->
    {timeout, 20, fun() -> fixture(fun(Root, Log) ->
        Script = filename:join(Root, "check"),
        ok = file:write_file(Script, ~"""
            #!/usr/bin/env escript
            main(["early"]) -> io:format("All 12 tests passed.~n"), halt(0);
            main(["stale"]) -> io:format("~nZEV_RELEASE_COMPLETE stale~n");
            main([Action]) ->
                io:format("~nZEV_RELEASE_COMPLETE ~s~n", [os:getenv("ZEV_RELEASE_CHECK")]),
                case Action of
                    "fail" -> halt(7);
                    "timeout" -> timer:sleep(30000);
                    "done" -> ok
                end.
            """),
        Check = fun(Action) -> run(Root, ["escript", Script, Action], #{timeout => 2000}) end,
        ?assertEqual(ok, Check("done")),
        [?assertError({release, _}, Check(Action)) || Action <- ["early", "stale", "fail", "timeout"]],
        ?assertNotEqual(nomatch, binary:match(zev_tool_files:read(Log), ~"ZEV_RELEASE_COMPLETE"))
    end) end}.

%% An OTP child can exit zero before printing its final EUnit summary.
%% Use the real bootstrap with only rebar3 replaced by a disposable command.
nested_rebar_test_() ->
    {timeout, 25, fun() -> fixture(fun(Root, Log) ->
        Integration = filename:dirname(filename:dirname(filename:absname(?FILE))),
        [zev_tool_files:copy(filename:join([Integration, "../../scripts", File]),
            filename:join([Root, "scripts", File])) || File <- ["zev_tooling.erl", "release_metadata"]],
        ok = file:make_dir(filename:join(Root, "tools")),
        Rebar = filename:join(Root, "rebar3"),
        ok = file:write_file(Rebar, ~"""
            #!/bin/sh
            test -z "$ZEV_RELEASE_CHECK" || exit 2
            case "$MODE" in
                done) printf '\033[0mAll 1 tests passed.\033[0m\n' ;;
                early) echo 'Running EUnit tests...' ;;
                wait) echo $$; exec sleep 30 ;;
            esac
            """),
        ok = file:change_mode(Rebar, 8#755),
        Check = fun(Mode) ->
            Env = [{"PATH", Root ++ ":" ++ os:getenv("PATH")}, {"MODE", Mode}],
            run(Root, ["escript", "scripts/release_metadata", "--test"], #{env => Env, timeout => 3500})
        end,
        ?assertEqual(ok, Check("done")),
        ?assertError({release, _}, Check("early")),
        ?assertNotEqual(nomatch, binary:match(zev_tool_files:read(Log), ~"missing_completion")),
        ?assertError({release, _}, Check("wait")),
        Pid = binary_to_list(string:trim(zev_tool_files:read(Log))),
        {Status, _} = zev_tool_process:run(["/bin/kill", "-0", Pid], #{cwd => Root}, 2000),
        ?assertNotEqual(0, Status)
    end) end}.

run(Root, Args, Opts) ->
    zev_release_runner:run(Root, "fixture", Args, maps:merge(#{timeout => 5000}, Opts)).

fixture(Fun) ->
    zev_tool_files:temporary(fun(Root) ->
        Old = os:getenv("RELEASE_LOG_DIR"),
        true = os:putenv("RELEASE_LOG_DIR", Root),
        try Fun(Root, filename:join(Root, "fixture.log"))
        after
            case Old of
                false -> os:unsetenv("RELEASE_LOG_DIR");
                _ -> os:putenv("RELEASE_LOG_DIR", Old)
            end
        end
    end).
