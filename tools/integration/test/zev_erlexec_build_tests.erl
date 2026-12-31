-module(zev_erlexec_build_tests).
-include_lib("eunit/include/eunit.hrl").

guarded_build_hook_test_() ->
    {timeout, 30, fun() -> zev_tool_files:temporary(fun(Work) ->
        Root = filename:dirname(filename:dirname(filename:absname(?FILE))),
        Tools = filename:join(Work, "tools' build"),
        [ok = zev_tool_files:write(filename:join(Tools, Path), read(Root, Path)) || Path <-
            ["rebar.config", "rebar.config.script", "scripts/prepare_erlexec",
             "patches/erlexec-process-groups.patch"]],
        Dependency = filename:join(Tools, "lib/erlexec"),
        Source = "c_src/exec_impl.cpp",
        Patched = read(code:lib_dir(erlexec), Source),
        ok = zev_tool_files:write(filename:join(Dependency, Source), Patched),
        Patch = filename:join(Tools, "patches/erlexec-process-groups.patch"),
        %% The build supplies patched source. Reverse it only in this disposable
        %% fixture to exercise the helper's original-source path as well.
        ?assertMatch({0, _}, zev_tool_process:run(
            ["patch", "--batch", "-R", "-p1", "-i", Patch], #{cwd => Dependency}, 3000)),
        Original = read(Dependency, Source),
        ?assertNotEqual(Original, Patched),
        FakeMake = filename:join(Tools, "bin/make"),
        ok = zev_tool_files:write(FakeMake,
            ~"#!/bin/sh\ntest \"$1\" = -C && test \"$2\" = c_src && test \"$3\" = BASEDIR=.. || exit 99\nprintf 'make\\n' >> \"$ZEV_TEST_MAKE_LOG\"\n"),
        ok = file:change_mode(FakeMake, 8#755),
        Script = filename:join(Tools, "rebar.config.script"),
        {ok, Config} = file:consult(filename:join(Tools, "rebar.config")),
        {ok, Effective} = file:script(Script, [{'CONFIG', Config}, {'SCRIPT', Script}]),
        [{compile, Command}] = proplists:get_value(pre_hooks, Effective),
        Log = filename:join(Tools, "make.log"),
        Options = #{cwd => Tools, env => [
            {"PATH", filename:join(Tools, "bin") ++ ":" ++ os:getenv("PATH")},
            {"REBAR_DEPS_DIR", filename:join(Tools, "lib")}, {"ZEV_TEST_MAKE_LOG", Log}]},
        Run = fun() -> zev_tool_process:run(["/bin/sh", "-c", Command], Options, 10000) end,
        ?assertMatch({0, _}, Run()),
        ?assertEqual(Patched, read(Dependency, Source)),
        ?assertMatch({0, _}, Run()),
        ?assertEqual(Patched, read(Dependency, Source)),
        ?assertEqual(~"make\nmake\n", zev_tool_files:read(Log)),
        Unexpected = <<Patched/binary, "\n// unexpected dependency source\n">>,
        ok = zev_tool_files:write(filename:join(Dependency, Source), Unexpected),
        {1, Message} = Run(),
        ?assertNotEqual(nomatch, binary:match(Message, ~"Unexpected erlexec source")),
        ?assertEqual(Unexpected, read(Dependency, Source)),
        ?assertEqual(~"make\nmake\n", zev_tool_files:read(Log))
    end) end}.

read(Root, Path) -> zev_tool_files:read(filename:join(Root, Path)).
