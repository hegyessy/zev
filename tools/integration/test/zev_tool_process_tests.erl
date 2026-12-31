-module(zev_tool_process_tests).
-include_lib("eunit/include/eunit.hrl").

relative_executable_test() -> zev_tool_files:temporary(fun(Work) ->
    Script = filename:join(Work, "bin/probe"),
    ok = zev_tool_files:write(Script, <<"#!/bin/sh\nprintf '%s' \"$1\"\n">>),
    ok = file:change_mode(Script, 8#755),
    [begin
        ?assertEqual({0, <<"literal argument">>}, zev_tool_process:run(
            [Program, "literal argument"], #{cwd => Work}, 5000))
    end || Program <- ["bin/probe", "./bin/probe"]]
end).

separate_streams_test() ->
    ?assertMatch(#{status := 0, stdout := <<"{\"version\":1}\n">>, stderr := <<"build diagnostic\n">>},
        zev_tool_process:capture(["/bin/sh", "-c", "printf '{\"version\":1}\\n'; printf 'build diagnostic\\n' >&2"],
            #{cwd => "/tmp"}, 3000)).

argv_cwd_environment_and_exit_test() ->
    zev_tool_files:temporary(fun(Dir) ->
        Options = #{cwd => Dir, env => [{"ZEV_TEST_VALUE", "a value ; $(literal)"}]},
        {0, Physical} = zev_tool_process:run(["/bin/pwd", "-P"], Options, 1000),
        {23, Output} = zev_tool_process:run(["/bin/sh", "-c",
            "pwd; printf '%s\\n' \"$ZEV_TEST_VALUE\" \"$1\"; printf error >&2; exit 23", "probe",
            "spaces ; $(literal)"], Options, 3000),
        ?assertEqual(iolist_to_binary([Physical, "a value ; $(literal)\nspaces ; $(literal)\nerror"]), Output),
        ?assertEqual(false, os:getenv("ZEV_TEST_VALUE"))
    end).

unset_inherited_variable_test() ->
    ?assertNotEqual(false, os:getenv("HOME")),
    ?assertEqual({0, <<"unset">>}, zev_tool_process:run(["/bin/sh", "-c", "printf %s \"${HOME-unset}\""],
        #{cwd => "/tmp", env => [{"HOME", false}]}, 3000)),
    ?assertNotEqual(false, os:getenv("HOME")).

%% erlexec's port program exits during startup without SHELL, so only a
%% fresh VM, started without one, shows whether the helper supplies it.
missing_shell_test_() ->
    [{Name, {timeout, 30, fun() -> fresh_vm(Env) end}} ||
        {Name, Env} <- [{"absent", ["-u", "SHELL"]}, {"empty", ["SHELL="]}]].

fresh_vm(Env) ->
    Paths = lists:append([["-pa", filename:dirname(code:which(M))] || M <- [exec, zev_tool_process]]),
    Probe = "try zev_tool_process:run([\"/bin/sh\", \"-c\", \"printf %s \\\"$SHELL\\\"\"], #{cwd => \"/tmp\"}, 5000) of "
        "{0, Output} -> io:put_chars(Output), halt(0) "
        "catch Class:Reason -> io:format(\"~p:~p\", [Class, Reason]), halt(1) end.",
    ?assertEqual({0, <<"/bin/sh">>}, zev_tool_process:run(["/usr/bin/env" | Env] ++
        [filename:join([code:root_dir(), "bin", "erl"]), "-noshell" | Paths] ++ ["-eval", Probe],
        #{cwd => "/tmp"}, 20000)).

pty_input_and_graceful_exit_test() ->
    Pid = zev_tool_process:start(["/bin/sh", "-c", "test -t 0 && echo PTY; read line; echo got:$line"],
        #{cwd => "/tmp", pty => true}),
    try
        zev_tool_process:until(Pid, fun(#{output := O}) -> contains(O, <<"PTY">>) end, 3000),
        ok = zev_tool_process:send(Pid, <<"hello\n">>),
        #{status := 0, output := Output} = zev_tool_process:until(Pid,
            fun(#{status := S}) -> S =/= running end, 3000),
        ?assert(contains(Output, <<"got:hello">>))
    after zev_tool_process:stop(Pid) end.

quit_requires_successful_exit_test() ->
    [begin
        Process = zev_tool_process:start(["/bin/sh", "-c",
            "echo READY; read line; test \"$line\" = 'q().' || exit 99; exit " ++ integer_to_list(Status)],
            #{cwd => "/tmp", pty => true}),
        try
            zev_tool_process:output(Process, <<"READY">>, 3000),
            case Status of
                0 -> ?assertEqual(ok, zev_tool_process:quit(Process));
                7 -> ?assertError({badmatch, #{status := 7}}, zev_tool_process:quit(Process))
            end
        after zev_tool_process:stop(Process) end
    end || Status <- [0, 7]].

%% Reproduce the native race deterministically: the parent is still assigning
%% the group when the child's competing setpgid fails. Run a fresh manager so
%% interposition cannot affect this VM's unrelated commands or cleanup.
group_creation_handshake_test_() ->
    case os:type() of
        {unix, darwin} -> group_creation_handshake("DYLD_INSERT_LIBRARIES", ["-dynamiclib"]);
        {unix, linux} -> group_creation_handshake("LD_PRELOAD", ["-shared", "-fPIC", "-ldl"]);
        _ -> []
    end.
group_creation_handshake(Variable, Flags) ->
    {timeout, 30, fun() -> zev_tool_files:temporary(fun(Work) ->
        Root = filename:dirname(filename:dirname(filename:absname(?FILE))),
        Source = filename:join(Root, "test/fixtures/group_creation_race.c"),
        LibraryName = case Variable of
            "LD_PRELOAD" -> "group_creation_race.so";
            _ -> "group creation race.so"
        end,
        Library = filename:join(Work, LibraryName),
        ?assertMatch({0, _}, zev_tool_process:run(
            ["cc", "-o", Library, Source | Flags], #{cwd => Work}, 10000)),
        Wrapper = filename:join(Work, "group race port"),
        ?assertMatch({0, _}, zev_tool_process:run(
            ["cc", "-o", Wrapper, filename:join(Root, "test/fixtures/group_race_port.c")],
            #{cwd => Work}, 10000)),
        [group_probe(Variable, Library, Wrapper, Deny) || Deny <- [false, true]]
    end) end}.

group_probe(Variable, Library, Wrapper, Deny) ->
    Paths = lists:append([["-pa", filename:dirname(code:which(M))] || M <- [exec, zev_tool_process]]),
    {Preload, LibraryEnv} = case Variable of
        "LD_PRELOAD" ->
            %% LD_PRELOAD cannot escape spaces. Search for the basename using
            %% LD_LIBRARY_PATH, whose directory entries can contain spaces.
            Directory = filename:dirname(Library),
            Search = case os:getenv("LD_LIBRARY_PATH") of
                Unset when Unset =:= false; Unset =:= "" -> Directory;
                Existing -> Directory ++ ":" ++ Existing
            end,
            {filename:basename(Library), [{"LD_LIBRARY_PATH", Search}]};
        _ -> {Library, []}
    end,
    Env = [{"SHELL", "/bin/sh"}, {"ZEV_TEST_PRELOAD_VARIABLE", Variable},
        {"ZEV_TEST_GROUP_LIBRARY", Preload}, {"ZEV_TEST_EXEC_PORT", exec:default(portexe)},
        {"ZEV_TEST_DENY_PARENT_GROUP", case Deny of true -> "1"; false -> false end} | LibraryEnv],
    Probe = lists:flatten(io_lib:format(
        "{ok, _} = exec:start([{portexe, ~tp}, {env, ~tp}]), "
        "Result = zev_tool_process:run([\"/bin/sh\", \"-c\", \"printf GROUP_READY\"], #{cwd => \"/tmp\"}, 5000), "
        "case {~tp, Result} of "
        "{false, {0, <<\"GROUP_READY\">>}} -> halt(0); "
        "{true, {1, Output}} -> case {binary:match(Output, <<\"Cannot verify process group\">>), "
        "binary:match(Output, <<\"GROUP_READY\">>)} of "
        "{{_, _}, nomatch} -> halt(0); _ -> io:format(\"~~tp\", [Result]), halt(1) end; "
        "_ -> io:format(\"~~tp\", [Result]), halt(1) end.", [Wrapper, Env, Deny])),
    ?assertEqual({0, <<>>}, zev_tool_process:run(
        [filename:join([code:root_dir(), "bin", "erl"]), "-noshell" | Paths] ++ ["-eval", Probe],
        #{cwd => "/tmp"}, 20000)).

cleanup_test_() ->
    [{Name ++ Suffix, {timeout, 15, fun() -> cleanup(Mode, Pty) end}} ||
        {Pty, Suffix} <- [{false, " (pipes)"}, {true, " (PTY)"}], {Name, Mode} <-
        [{"timeout", timeout}, {"owner dies", owner}, {"SIGKILL", kill}, {"forced stop", stop}]].

cleanup(Mode, Pty) ->
    Owner = self(),
    {Pid, Child} = case Mode of
        owner ->
            Worker = spawn(fun() ->
                Process = start_tree(Pty),
                Id = child(Process),
                Owner ! {tree, Process, Id},
                receive die -> exit(test_failure) end
            end),
            receive {tree, Process, Id} -> Worker ! die, {Process, Id} after 3000 -> error(owner_timeout) end;
        _ -> Process = start_tree(Pty), {Process, child(Process)}
    end,
    try
        case Mode of
            timeout -> ?assertException(error, {process_timeout, _},
                zev_tool_process:until(Pid, fun(_) -> false end, 50));
            kill -> ok = zev_tool_process:signal(Pid, 9),
                ?assertMatch(#{status := {signal, sigkill, _}}, zev_tool_process:until(Pid,
                    fun(#{status := S}) -> S =/= running end, 3000));
            _ -> ok
        end
    after
        case Mode of owner -> ok; _ -> zev_tool_process:stop(Pid) end
    end,
    gone(Child, erlang:monotonic_time(millisecond) + 5000).

start_tree(Pty) ->
    zev_tool_process:start(["/bin/sh", "-c", "trap '' TERM; sleep 60 & echo CHILD:$!; wait"],
        #{cwd => "/tmp", pty => Pty}).
child(Pid) ->
    #{output := Output} = zev_tool_process:until(Pid,
        fun(#{output := O}) -> re:run(O, <<"CHILD:[0-9]+\\r?\\n">>) =/= nomatch end, 3000),
    {match, [Child]} = re:run(Output, <<"CHILD:([0-9]+)">>, [{capture, [1], list}]), Child.
gone(Child, Deadline) ->
    case zev_tool_process:run(["/bin/kill", "-0", Child], #{cwd => "/tmp"}, 1000) of
        {0, _} ->
            ?assert(erlang:monotonic_time(millisecond) < Deadline), timer:sleep(50), gone(Child, Deadline);
        _ -> ok
    end.
contains(Bytes, Text) -> binary:match(Bytes, Text) =/= nomatch.
