-module(zev_cli_upgrade_tests).
-include_lib("eunit/include/eunit.hrl").

semver_test() ->
    Ordered = ["v0.1.0-alpha.9", "v0.1.0-alpha.10", "v0.1.0-beta", "v0.1.0", "v0.2.0", "v1.0.0"],
    [begin {ok, AV} = zev_cli_deps:semver(A), {ok, BV} = zev_cli_deps:semver(B),
        ?assertEqual(lt, zev_cli_deps:compare(AV, BV)) end || {A, B} <- lists:zip(lists:droplast(Ordered), tl(Ordered))],
    [?assertEqual(error, zev_cli_deps:semver(T)) || T <- ["0.1.0", "v01.0.0", "v1.0", "v1.0.0-alpha.01", "v1.0.0+build", "v1.0.0-", "v1.0.0-foo..bar", "v1.0.0\n"]],
    ?assertEqual("v0.1.0-alpha.10", zev_cli_upgrade:select(lists:sublist(Ordered, 2), [hd(Ordered)], undefined)),
    ?assertEqual("v0.1.0", zev_cli_upgrade:select(["v0.1.0", "v0.2.0-alpha.1"], ["v0.1.0"], undefined)),
    ?assertEqual("v0.2.0-alpha.1", zev_cli_upgrade:select(["v0.2.0-alpha.1"], ["v0.1.0"], "0.2.0-alpha.1")),
    ?assertEqual("v0.1.0-alpha.10", zev_cli_upgrade:select(Ordered, ["v0.1.0-alpha.9", "v0.1.0-alpha.8"], "v0.1.0-alpha.10")),
    ?assertThrow({cli_error, _}, zev_cli_upgrade:select(Ordered, ["v1.0.0"], "v0.1.0")),
    ?assertThrow({cli_error, _}, zev_cli_upgrade:select(Ordered, ["v0.1.0"], "99.0.0")),
    ?assertThrow({cli_error, _}, zev_cli_upgrade:select(["v0.2.0-alpha.1"], ["v0.1.0"], undefined)).

literal_rewrite_and_script_test() -> with_dir(fun(Root) ->
    Base = unicode:characters_to_binary(["%% café; untouched v0.1.0-alpha.9\r\n{deps,[\n", dep(zev, "mirror", "v0.1.0-alpha.9"),
        ",\n{other,{git,\"mirror\",{tag,\"v0.1.0-alpha.9\"}}} ]}.\n"]),
    Script = iolist_to_binary(["\"rebar.config.script\" = SCRIPT,\n{ok, _} = file:read_file(\".zev\"),\n",
        "D = ", dep(zev_tailwind, "mirror", "v0.1.0-alpha.9"), ",\n",
        "[{deps,proplists:get_value(deps,CONFIG)++[D]}|proplists:delete(deps,CONFIG)].\n"]),
    put_file(Root, "rebar.config", Base), put_file(Root, "rebar.config.script", Script),
    {ok, #{deps := Deps}} = zev_cli_deps:inspect(Root),
    ?assertEqual([zev, zev_tailwind], [maps:get(name,D) || D <- Deps]),
    Files = #{"rebar.config" => Base, "rebar.config.script" => Script, "rebar.lock" => missing},
    New = zev_cli_upgrade:rewrite(Files, Deps, "v0.1.0-alpha.10"),
    ?assertEqual(binary:replace(Base, ~"{tag, \"v0.1.0-alpha.9\"}", ~"{tag, \"v0.1.0-alpha.10\"}"), maps:get("rebar.config", New)),
    ?assertEqual(binary:replace(Script, ~"{tag, \"v0.1.0-alpha.9\"}", ~"{tag, \"v0.1.0-alpha.10\"}"), maps:get("rebar.config.script", New)),
    {ok, #{deps := Updated}} = zev_cli_deps:inspect(Root, New),
    ?assertEqual(["v0.1.0-alpha.10"], lists:usort([maps:get(tag,D) || D <- Updated])),
    ?assertEqual(Base, read(Root,"rebar.config"))
end).

literal_sigil_tags_test() -> with_dir(fun(Root) ->
    [begin
        Base = iolist_to_binary(["{deps,[{zev,{git_subdir,\"mirror\",{tag,", Literal, "},\"apps/zev\"}}]}.\n"]),
        put_file(Root, "rebar.config", Base),
        {ok, #{deps := Deps}} = zev_cli_deps:inspect(Root),
        New = zev_cli_upgrade:rewrite(#{"rebar.config" => Base}, Deps, "v0.2.0"),
        put_file(Root, "rebar.config", maps:get("rebar.config", New)),
        {ok, #{deps := [Updated]}} = zev_cli_deps:inspect(Root),
        ?assertEqual("v0.2.0", maps:get(tag, Updated))
    end || Literal <- ["~S\"v0.1.0\"", "~s(v0.1.0)"]]
end).

unsupported_dependencies_test() -> with_dir(fun(Root) ->
    Bad = ["{zev,{git_subdir,\"mirror\",{branch,\"main\"},\"apps/zev\"}}",
        "{zev,{git_subdir,\"mirror\",{ref,\"abc\"},\"apps/zev\"}}",
        "{zev,{path,\"../zev\"}}", "zev", "{zev,\"0.1.0\"}",
        "{zev,{git_subdir,\"mirror\",{tag,\"v0.1.0\"},\"wrong\"}}",
        dep(zev,"one","v0.1.0") ++ "," ++ dep(zev_cli,"two","v0.1.0"),
        dep(zev,"one","v0.1.0") ++ "," ++ dep(zev,"one","v0.1.0")],
    [begin put_file(Root,"rebar.config",["{deps,[",D,"]}.\n"]),
        ?assertMatch({error,_}, zev_cli_deps:inspect(Root)) end || D <- Bad],
    put_file(Root,"rebar.config","{deps,[]}.\n"), ?assertMatch({error,_}, zev_cli_deps:inspect(Root)),
    put_file(Root,"rebar.config",["{project_app_dirs,[\"apps/*\"]}.\n{deps,[",dep(zev,"one","v0.1.0"),"]}.\n"]),
    ?assertMatch({error,_}, zev_cli_deps:inspect(Root))
end).

profile_packages_test() -> with_dir(fun(Root) ->
    put_file(Root, "rebar.config", "{deps,[{zev,\"~> 0.10.0\"}]}.\n"
        "{profiles,[{test,[{deps,[{zev_web,\"~> 0.10.0\"}]}]}]}.\n"),
    ?assertMatch({error, "Move Ze'ev dependencies" ++ _}, zev_cli_deps:inspect(Root))
end).

registry_versions_test() -> with_dir(fun(Root) ->
    Base = ~"""
        %% Keep "~> 0.10.0" here.
        {deps,[{zev, "~> 0.10.0"}, {zev_extra, "~> 0.10.0"},
            {zev_dev, "~> 0.10.0"}]}.
        """,
    put_file(Root,"rebar.config",Base),
    {ok,#{deps := Deps}} = zev_cli_deps:inspect(Root),
    ?assertEqual([{zev,registry,"v0.10.0"},{zev_dev,registry,"v0.10.0"}],
        [{maps:get(name,D),maps:get(url,D),maps:get(tag,D)} || D <- Deps]),
    New = zev_cli_upgrade:rewrite(#{"rebar.config" => Base},Deps,"v0.11.0-rc.1"),
    ?assertEqual(~"""
        %% Keep "~> 0.10.0" here.
        {deps,[{zev, "~> 0.11.0-rc.1"}, {zev_extra, "~> 0.10.0"},
            {zev_dev, "~> 0.11.0-rc.1"}]}.
        """, maps:get("rebar.config",New)),
    [begin put_file(Root,"rebar.config",["{deps,[",D,"]}.\n"]),
        ?assertMatch({error,_}, zev_cli_deps:inspect(Root)) end ||
        D <- ["{zev,\"~> 0.10\"}", ["{zev,\"~> 0.10.0\"},",dep(zev_dev,"mirror","v0.10.0")]]]
end).

separate_repository_packages_test() -> with_dir(fun(Root) ->
    put_file(Root,"rebar.config",["{deps,[",dep(zev,"one","v0.1.0"),
        ",{zev_extra,{git,\"git@github.com:example/zev_extra.git\",{tag,\"v0.1.0\"}}}]}.\n"]),
    {ok,#{deps := Deps}} = zev_cli_deps:inspect(Root),
    ?assertEqual([zev], [maps:get(name,D) || D <- Deps]),
    put_file(Root,"rebar.config","{deps,[{zev_extra,{git,\"git@github.com:example/zev_extra.git\",{tag,\"v0.1.0\"}}}]}.\n"),
    ?assertMatch({error,_}, zev_cli_deps:inspect(Root))
end).

dynamic_pin_test() -> with_dir(fun(Root) ->
    put_file(Root,"rebar.config","{deps,[]}.\n"),
    Script = ~"Tag = \"v0.1.0\", [{deps,[{zev,{git_subdir,\"mirror\",{tag,Tag},\"apps/zev\"}}]}].\n",
    put_file(Root,"rebar.config.script",Script),
    {ok,#{deps := Deps}} = zev_cli_deps:inspect(Root),
    ?assertThrow({cli_error,_}, zev_cli_upgrade:rewrite(#{"rebar.config" => read(Root,"rebar.config"), "rebar.config.script" => Script}, Deps,"v0.2.0"))
end).

linked_rollback_test() -> with_dir(fun(Root) ->
    put_file(Root, "external", ~"unchanged"),
    ok = file:make_symlink("external", filename:join(Root, "rebar.config")),
    ?assertThrow({cli_error, _}, zev_cli_upgrade:snapshot(Root, [])),
    Original = #{"rebar.config" => ~"original"},
    ?assertThrow({cli_error, "Upgrade stopped with an incomplete rollback." ++ _},
        zev_cli_upgrade:apply_upgrade(Root, Original, Original#{"rebar.config" := ~"new"},
                                      [], "v0.13.0", fun(_, _, _) -> error(unexpected_build) end)),
    ?assertEqual(~"unchanged", read(Root, "external"))
end).

partial_rollback_test() -> with_dir(fun(Root) ->
    %% Block the first restore, leaving two other files recoverable.
    Original = #{"rebar.config" => ~"original", "rebar.config.script" => missing,
                 "rebar.lock" => ~"old lock"},
    ok = file:make_dir(filename:join(Root, "rebar.config")),
    put_file(Root, "rebar.config.script", ~"temporary"),
    put_file(Root, "rebar.lock", ~"changed"),
    Rebar = fun(_, _, _) -> self() ! unexpected_build, 1 end,
    ?assertThrow({cli_error, "Upgrade stopped with an incomplete rollback." ++ _},
        zev_cli_upgrade:apply_upgrade(Root, Original, Original#{"rebar.config" := ~"new"},
                                      [], "v0.13.0", Rebar)),
    ?assertNot(filelib:is_file(filename:join(Root, "rebar.config.script"))),
    ?assertEqual(~"old lock", read(Root, "rebar.lock")),
    [Backup] = filelib:wildcard(filename:join(Root, ".zev-upgrade-backup-*/rebar.config")),
    ?assertEqual({ok, ~"original"}, file:read_file(Backup)),
    receive unexpected_build -> error(unexpected_build) after 0 -> ok end
end).

local_git_lifecycle_test_() -> {timeout, 40, fun() -> with_dir(fun(Root) ->
    Repo = filename:join(Root,"repository with spaces"), ok = file:make_dir(Repo),
    command(Repo,"git",["init","-q"]),
    command(Repo,"git",["-c","user.name=Test","-c","user.email=test@example.invalid","commit","--allow-empty","-qm","initial"]),
    [command(Repo,"git",["tag",T]) || T <- ["v0.1.0-alpha.9","v0.1.0-alpha.10"]],
    Original = iolist_to_binary(["{deps,[",dep(zev,Repo,"v0.1.0-alpha.9"),"]}.\n"]),
    put_file(Root,"rebar.config",Original), put_file(Root,"rebar.lock",~"original lock bytes\n"),
    Project = #{root=>Root,build_root=>Root},
    Never = fun(_,_,_) -> error(rebar_must_not_run) end,
    ?assertEqual(0, zev_cli_upgrade:run(Project,#{dry_run=>true},Never)),
    ?assertEqual(Original,read(Root,"rebar.config")),
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{target=>"99.0.0"},Never)),
    put_file(Root,".zev",~"test_app\nbuild_root=.\n"),
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{},Never)), put_file(Root,".zev",~"test_app\n"),
    ok = filelib:ensure_dir(filename:join([Root,"_checkouts","zev","marker"])),
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{},Never)), ok=file:del_dir_r(filename:join(Root,"_checkouts")),
    put_file(Root,"rebar.config",["{deps,[",dep(zev,filename:join(Root,"missing-repository"),"v0.1.0-alpha.9"),"]}.\n"]),
    MissingRepoConfig=read(Root,"rebar.config"),
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{},Never)),
    ?assertEqual(MissingRepoConfig,read(Root,"rebar.config")),
    put_file(Root,"rebar.config",Original),
    %% The literal exists but the script would add an older dynamic pin after
    %% the rewrite. Hypothetical evaluation must reject this before any write.
    Override=iolist_to_binary(["[D]=proplists:get_value(deps,CONFIG),\n",
        "case D of {_,{_,_,{tag,\"v0.1.0-alpha.10\"},_}} -> ",
        "[{deps,[",dep(zev_tailwind,Repo,"v0.1.0-alpha.9"),"]}]; _ -> CONFIG end.\n"]),
    put_file(Root,"rebar.config.script",Override),
    ?assertEqual(1,zev_cli_upgrade:run(Project,#{},Never)),
    ?assertEqual(Original,read(Root,"rebar.config")),
    ?assertEqual(Override,read(Root,"rebar.config.script")),
    put_file(Root,"rebar.config.script",~"CONFIG.\n"),
    UpgradeFails = fun(_, ["upgrade", "zev"], _) ->
        put_file(Root,"rebar.lock",~"changed lock"), put_file(Root,"rebar.config.script",~"changed script"), 1;
        (_, ["eunit"], _) -> ?assertEqual(Original,read(Root,"rebar.config")),
            ?assertEqual(~"original lock bytes\n",read(Root,"rebar.lock")), 0 end,
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{},UpgradeFails)),
    ?assertEqual(Original,read(Root,"rebar.config")),
    ?assertEqual(~"CONFIG.\n",read(Root,"rebar.config.script")),
    TestFails = fun(_, ["upgrade", "zev"], _) -> put_file(Root,"rebar.lock",~"new lock"),0;
        (_, ["eunit"], _) -> 1 end,
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{},TestFails)),
    ?assertNotEqual(Original,read(Root,"rebar.config")),
    ?assertEqual(~"new lock",read(Root,"rebar.lock")),
    [_] = filelib:wildcard(filename:join(Root,".zev-upgrade-backup-*/rebar.config")),
    ?assertEqual(0, zev_cli_upgrade:run(Project,#{},Never)),
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{target=>"v0.1.0-alpha.9"},Never)),
    ?assertEqual(1, zev_cli_upgrade:run(Project,#{target=>"v0.1.0-alpha.9",dry_run=>true},Never))
end) end}.

%% Root ignores file modes, so a folder in a file's place is what cannot be
%% written here. The script sorts between the two files that must come back.
rollback_restores_what_it_can_test() -> with_dir(fun(Root) ->
    Config = iolist_to_binary(["{deps,[", dep(zev, "mirror", "v0.1.0"), "]}.\n"]),
    put_file(Root, "rebar.config", Config), put_file(Root, "rebar.config.script", ~"CONFIG.\n"),
    put_file(Root, "rebar.lock", ~"original lock\n"),
    {ok, #{deps := Deps}} = zev_cli_deps:inspect(Root),
    Original = zev_cli_upgrade:snapshot(Root, []),
    Planned = zev_cli_upgrade:rewrite(Original, Deps, "v0.2.0"),
    Upgrade = fun(Rebar) -> output(fun() ->
        try zev_cli_upgrade:apply_upgrade(Root, Original, Planned, Deps, "v0.2.0", Rebar)
        catch throw:{cli_error, Message} -> Message end
    end) end,
    %% The ordinary failure: rebar3 could not update, and every file returns.
    {Stopped, Ordinary} = Upgrade(fun(_, ["upgrade", "zev"], _) -> put_file(Root, "rebar.lock", ~"upgraded lock\n"), 3;
        (_, ["eunit"], _) -> 0 end),
    ?assertEqual("Upgrade stopped; original dependency files restored.", Stopped),
    ?assertNotEqual(nomatch, binary:match(Ordinary, ~"Dependency update failed: rebar3 upgrade exited with status 3.\n")),
    ?assertEqual(nomatch, binary:match(Ordinary, ~"dependency_failure")),
    ?assertEqual({Config, ~"original lock\n"}, {read(Root, "rebar.config"), read(Root, "rebar.lock")}),
    %% A failed restore: the script cannot be written back.
    Script = filename:join(Root, "rebar.config.script"),
    Test = self(),
    {Incomplete, Output} = Upgrade(fun(_, ["upgrade", "zev"], _) ->
            ok = file:delete(Script), ok = file:make_dir(Script),
            put_file(Root, "rebar.lock", ~"upgraded lock\n"), 1;
        (_, ["eunit"], _) -> Test ! verified, 0 end),
    ?assertEqual("Upgrade stopped with an incomplete rollback. Not restored: rebar.config.script.", Incomplete),
    ?assertEqual({Config, ~"original lock\n"}, {read(Root, "rebar.config"), read(Root, "rebar.lock")}),
    ?assert(filelib:is_dir(Script)),
    [?assertNotEqual({Line, nomatch}, {Line, binary:match(Output, Line)}) || Line <- [
        ~"Restored to the original: rebar.config, rebar.lock.\n",
        ~"Not restored: rebar.config.script (unsafe_path).\n",
        ~"The app now mixes original and upgraded files."]],
    ?assertEqual(nomatch, binary:match(Output, ~"write_failed")),
    %% The only copy of the original script was in memory; it is kept, with
    %% the command that puts it back once the folder is out of the way.
    [Saved] = filelib:wildcard(filename:join(Root, ".zev-upgrade-backup-*/rebar.config.script")),
    ?assertEqual({ok, ~"CONFIG.\n"}, file:read_file(Saved)),
    ?assertNotEqual(nomatch, binary:match(Output, ~"/rebar.config.script' 'rebar.config.script'\n")),
    %% A half-restored app is not built to "verify the original".
    receive verified -> error(verified_a_mixed_app) after 0 -> ok end
end).

output(Fun) ->
    Leader = group_leader(), Test = self(),
    Collector = spawn_link(fun Loop() -> receive {io_request, From, Ref, Request} ->
        Test ! {output, case Request of
            {put_chars, _, M, F, A} -> apply(M, F, A);
            {put_chars, _, Chars} -> Chars
        end},
        From ! {io_reply, Ref, ok}, Loop()
    end end),
    group_leader(Collector, self()),
    Result = try Fun() after group_leader(Leader, self()), unlink(Collector), exit(Collector, kill) end,
    {Result, unicode:characters_to_binary(printed())}.
printed() -> receive {output, Chars} -> [Chars | printed()] after 0 -> [] end.

%% A stand-in git on PATH answers for the repository: no test reaches a remote.
git_deadline_test_() -> {timeout, 20, fun() -> with_git(~"exec sleep 30\n", fun(Root) ->
    Started = erlang:monotonic_time(millisecond),
    Message = refusal(fun() -> zev_cli_upgrade:remote_tags(Root, "https://user:secret@git.invalid/zev.git", 1000) end),
    ?assert(erlang:monotonic_time(millisecond) - Started < 10000),
    ?assertNotEqual(nomatch, string:find(Message, "took longer than 1 seconds and was stopped")),
    ?assertEqual(nomatch, string:find(Message, "secret")),
    %% The stand-in replaced itself with sleep, so this is the process that waited.
    Pid = string:trim(binary_to_list(read(Root, "git-pid"))),
    ?assert(stopped(Pid, 50)),
    %% Whatever the developer's shell allows, Git may not ask on the terminal.
    %% An askpass program stays: editors and build servers answer through it.
    ?assertEqual(~"prompt=0 askpass=kept ssh-askpass=kept\n", read(Root, "git-env")),
    ?assertEqual(~"-c credential.interactive=false ls-remote --tags -- https://user:secret@git.invalid/zev.git\n",
        read(Root, "git-arguments"))
end) end}.

git_needs_credentials_test() ->
    %% Git's own last words when it would have prompted; it exits with 128.
    Asked = [~"""
        echo "fatal: could not read Username for 'https://git.invalid': terminal prompts disabled" >&2
        exit 128

        """, ~"""
        echo "git@git.invalid: Permission denied (publickey)." >&2
        echo "fatal: Could not read from remote repository." >&2
        exit 128

        """],
    [with_git(Script, fun(Root) ->
        Message = refusal(fun() -> zev_cli_upgrade:remote_tags(Root, "https://user:secret@git.invalid/zev.git", 5000) end),
        ?assertNotEqual(nomatch, string:find(Message, "needs credentials")),
        ?assertNotEqual(nomatch, string:find(Message, "never prompts")),
        ?assertEqual(nomatch, string:find(Message, "git.invalid")),
        put_file(Root, "rebar.config", ["{deps,[", dep(zev, "https://git.invalid/zev.git", "v0.1.0"), "]}.\n"]),
        Never = fun(_, _, _) -> error(rebar_must_not_run) end,
        ?assertEqual(1, zev_cli_upgrade:run(#{root => Root, build_root => Root}, #{dry_run => true}, Never))
    end) || Script <- Asked],
    %% Any other failure keeps its own message, and an answer is still read.
    with_git(~"echo \"fatal: repository not found\" >&2\nexit 128\n", fun(Root) ->
        Message = refusal(fun() -> zev_cli_upgrade:remote_tags(Root, "https://git.invalid/zev.git", 5000) end),
        ?assertNotEqual(nomatch, string:find(Message, "Cannot list release tags")),
        ?assertEqual(nomatch, string:find(Message, "credentials"))
    end),
    with_git(~"printf 'abc\\trefs/tags/v0.2.0\\nabc\\trefs/tags/nightly\\n'\n", fun(Root) ->
        ?assertEqual(["v0.2.0"], zev_cli_upgrade:remote_tags(Root, "https://git.invalid/zev.git", 5000))
    end).

with_git(Script, Fun) -> with_dir(fun(Root) ->
    Bin = filename:join(Root, "stand-in"), ok = file:make_dir(Bin),
    put_file(Bin, "git", ["#!/bin/sh\necho $$ > '", Root, "/git-pid'\n",
        "echo \"prompt=$GIT_TERMINAL_PROMPT askpass=${GIT_ASKPASS-unset} ssh-askpass=${SSH_ASKPASS-unset}\" > '", Root, "/git-env'\n",
        "echo \"$*\" > '", Root, "/git-arguments'\n", Script]),
    ok = file:change_mode(filename:join(Bin, "git"), 8#755),
    Names = ["PATH", "GIT_TERMINAL_PROMPT", "GIT_ASKPASS", "SSH_ASKPASS"],
    Before = [{Name, os:getenv(Name)} || Name <- Names],
    os:putenv("PATH", Bin ++ ":" ++ os:getenv("PATH")),
    [os:putenv(Name, Value) || {Name, Value} <- [{"GIT_TERMINAL_PROMPT", "1"},
        {"GIT_ASKPASS", "kept"}, {"SSH_ASKPASS", "kept"}]],
    try Fun(Root) after
        [case Value of false -> os:unsetenv(Name); _ -> os:putenv(Name, Value) end || {Name, Value} <- Before]
    end
end).
refusal(Fun) -> try Fun() of _ -> error(accepted) catch throw:{cli_error, Message} -> Message end.
stopped(_, 0) -> false;
stopped(Pid, Tries) ->
    case os:cmd("kill -0 " ++ Pid ++ " 2>/dev/null && echo running") of
        [] -> true;
        _ -> timer:sleep(100), stopped(Pid, Tries - 1)
    end.

dep(Name,Url,Tag) -> lists:flatten(io_lib:format("{~p, {git_subdir, ~tp, {tag, ~tp}, ~tp}}",[Name,Url,Tag,"apps/"++atom_to_list(Name)])).
put_file(Root,Name,Data) -> ok=file:write_file(filename:join(Root,Name),Data).
read(Root,Name) -> {ok,Data}=file:read_file(filename:join(Root,Name)),Data.
with_dir(Fun) ->
    Root=filename:join("/tmp","zev-upgrade-test-"++integer_to_list(erlang:unique_integer([positive,monotonic]))),
    ok=file:make_dir(Root), put_file(Root,".zev",~"test_app\n"),
    try Fun(Root) after file:del_dir_r(Root) end.
command(Root,Exe,Args) ->
    Port=open_port({spawn_executable,os:find_executable(Exe)},[binary,exit_status,stderr_to_stdout,{args,Args},{cd,Root}]),
    collect(Port,[]).
collect(Port,Acc) -> receive
    {Port,{data,D}} -> collect(Port,[D|Acc]);
    {Port,{exit_status,0}} -> iolist_to_binary(lists:reverse(Acc));
    {Port,{exit_status,S}} -> error({command_failed,S,Acc})
end.

remote_tag_deadline_test_() ->
    {timeout, 20, fun() -> with_dir(fun(Root) ->
        Git = filename:join(Root, "git"),
        ok = file:write_file(Git, ~"""
            #!/bin/sh
            test "$GIT_TERMINAL_PROMPT" = 0 && test "$GCM_INTERACTIVE" = never || exit 2
            test "$*" = '-c credential.interactive=false ls-remote --tags -- fixture' || exit 3
            if test -f stall; then trap '' TERM; sleep 16; exit 4; fi
            printf 'abc\trefs/tags/v0.1.0\n'
            """),
        ok = file:change_mode(Git, 8#755),
        Path = os:getenv("PATH"),
        try
            true = os:putenv("PATH", Root ++ ":" ++ Path),
            ?assertEqual(["v0.1.0"], zev_cli_upgrade:remote_tags(Root, "fixture", 1000)),
            ok = file:write_file(filename:join(Root, "stall"), <<>>),
            ?assertThrow({cli_error, "Listing release tags took longer" ++ _}, zev_cli_upgrade:remote_tags(Root, "fixture", 1000))
        after os:putenv("PATH", Path) end
    end) end}.
