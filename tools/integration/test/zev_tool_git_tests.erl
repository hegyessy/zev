-module(zev_tool_git_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

local_fixture_test_() -> {timeout, 30, fun() -> zev_tool_files:temporary(fun(Work) ->
    Source = filename:join(Work, "source repo"), Target = filename:join(Work, "local repository"),
    ok = file:make_dir(Source), Env = zev_tool_git:environment("Fixture Test"),
    zev_tool_git:run(["init", "-q", "-b", "main"], Source, Env),
    ok = zev_tool_files:write(filename:join(Source, ".gitignore"), <<"_build/\n">>),
    ok = zev_tool_files:write(filename:join(Source, "tracked"), <<"tracked bytes">>),
    zev_tool_git:run(["add", "."], Source, Env),
    zev_tool_git:run(["-c", "commit.gpgsign=false", "commit", "-qm", "Source"], Source, Env),
    ok = zev_tool_files:write(filename:join(Source, "untracked"), <<"new executable">>),
    ok = file:change_mode(filename:join(Source, "untracked"), 8#755),
    ok = zev_tool_files:write(filename:join(Source, "café file"), <<"unicode path bytes">>),
    ok = file:make_symlink("untracked", filename:join(Source, "alias")),
    ok = zev_tool_files:write(filename:join(Source, "_build/ignored"), <<"build bytes">>),
    ok = zev_tool_git:snapshot(Source, Target, Env),
    ?assertEqual(<<"tracked bytes">>, zev_tool_files:read(filename:join(Target, "tracked"))),
    ?assertEqual(<<"unicode path bytes">>, zev_tool_files:read(filename:join(Target, "café file"))),
    ?assertEqual({ok, "untracked"}, file:read_link(filename:join(Target, "alias"))),
    {ok, Info} = file:read_file_info(filename:join(Target, "untracked")),
    ?assertEqual(8#755, Info#file_info.mode band 8#777),
    ?assertNot(filelib:is_dir(filename:join(Target, "_build"))),
    zev_tool_git:commit(Target, Env, "Snapshot"),
    ?assertEqual(<<>>, zev_tool_git:run(["status", "--porcelain"], Target, Env))
end) end}.
