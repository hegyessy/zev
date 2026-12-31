%% Disposable source repositories.
-module(zev_tool_git).
-export([environment/1, snapshot/3, commit/3, run/3]).

environment(Name) ->
    [{"GIT_AUTHOR_NAME", Name}, {"GIT_COMMITTER_NAME", Name},
     {"GIT_AUTHOR_EMAIL", "test@example.invalid"}, {"GIT_COMMITTER_EMAIL", "test@example.invalid"}].

%% Copy tracked and new files, never ignored ones.
snapshot(Source, Target, Env) ->
    ok = file:make_dir(Target),
    Names = binary:split(run(["ls-files", "--cached", "--others", "--exclude-standard", "-z"], Source, Env),
        <<0>>, [global, trim_all]),
    [begin
        Path = filename:join(Source, Name),
        case file:read_link_info(Path) of
            {ok, _} -> zev_tool_files:copy(Path, filename:join(Target, Name));
            {error, enoent} -> ok
        end
    end || Name <- lists:usort(Names)],
    run(["init", "-q", "-b", "main"], Target, Env), ok.

commit(Directory, Env, Message) ->
    run(["add", "."], Directory, Env),
    run(["-c", "commit.gpgsign=false", "commit", "-qm", Message], Directory, Env).

run(Args, Cwd, Env) ->
    case zev_tool_process:run(["git" | Args], #{cwd => Cwd, env => Env}, 180000) of
        {0, Output} -> Output;
        {Status, Output} -> error({git_failed, Args, Status, Output})
    end.
