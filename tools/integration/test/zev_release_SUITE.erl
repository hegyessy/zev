%% Recovery tests use real disposable Git repositories and fake GitHub boundaries.
-module(zev_release_SUITE).
-include_lib("stdlib/include/assert.hrl").
-export([suite/0, all/0, init_per_suite/1, end_per_suite/1, preparation/1, version_selection/1, automatic_preparation/1, plain_release/1, empty_changes/1, invalid_plan/1, immutable_tags/1, publication_retry/1, candidate_reuse/1, homebrew_retry/1, followup_retry/1, logs_and_timeout/1]).
suite() -> [{timetrap, {minutes, 5}}].
all() -> [preparation, version_selection, automatic_preparation, plain_release, empty_changes, invalid_plan, immutable_tags, publication_retry, candidate_reuse, homebrew_retry, followup_retry, logs_and_timeout].
init_per_suite(Config) -> zev_release:load_metadata(ct:get_config(root)), Config.
end_per_suite(_) -> ok.

fixture(Fun) -> zev_tool_files:temporary(fun(Root) ->
    Source = ct:get_config(root),
    [zev_tool_files:copy(filename:join(Source, N), filename:join(Root, N)) ||
        N <- ["apps", "docs", "examples", "experiments", "scripts", "tools", "README.md", "CHANGELOG.md",
            "AGENTS.md", "LICENSE", "rebar.lock", ".gitignore"]],
    Fun(Root)
end).
prepare(Root) ->
    V = zev_release_metadata:next_version(zev_release_metadata:current_version(Root)),
    add_change(Root),
    zev_release_files:prepare(Root, V), V.
add_change(Root) ->
    File = filename:join(Root, "CHANGELOG.md"),
    ok = file:write_file(File, binary:replace(read(File), <<"## Unreleased\n">>, <<"## Unreleased\n\n- A reviewed feature.\n">>)).
%% Create a future alpha release with complete metadata and documentation, so
%% promotion and prerelease recovery remain covered after any source release.
alpha_fixture(Root) ->
    Plain = zev_release_files:next_version(
        zev_release_files:next_version(zev_release_metadata:current_version(Root), fix), feature),
    Alpha = b([Plain, "-alpha.9"]),
    add_change(Root), zev_release_files:prepare(Root, Alpha), add_change(Root),
    Plain.
preparation(_) -> fixture(fun(Root) ->
    Changelog = filename:join(Root, "CHANGELOG.md"),
    ok = file:write_file(Changelog, binary:replace(read(Changelog), ~"## Unreleased\n",
        ~"## Unreleased\n\n- [HTML](docs/site/priv/views/docs/html.md#limits) and [metrics](examples/metrics/README.md)\n")),
    Protected = [{P, read(P)} || P <- filelib:wildcard(filename:join(Root, "**/*")), filelib:is_regular(P),
        lists:any(fun(N) -> lists:member(N, filename:split(P)) end, ["history", "examples"]) orelse
        lists:prefix("history_", filename:basename(P)) orelse filename:basename(P) =:= "rebar.lock"],
    V = prepare(Root), ?assertEqual(V, maps:get(<<"version">>, zev_release_files:read_plan(Root))),
    Notes = read(filename:join(Root, ".release/notes.md")),
    [?assertNotEqual(nomatch, binary:match(Notes, Text)) || Text <-
        [~"A reviewed feature.", b(["bin/zev upgrade ", V, " --dry-run"]),
         ~"rebar.config.script", ~"[HTML](https://hegyessy.github.io/zev-docs/docs/html/#limits)",
         b(["[metrics](https://github.com/hegyessy/zev/blob/v", V, "/examples/metrics/README.md)"])]],
    [?assertEqual(nomatch, binary:match(Notes, Text)) || Text <- [~"alpha.9", ~"localhost"]],
    [?assertEqual(Bytes, read(P)) || {P, Bytes} <- Protected],
    docs(Root),
    Page = filename:join(Root, unicode:characters_to_list(["docs/site/priv/views/docs/history/", zev_release_files:slug(V), ".md"])),
    First = read(Page), ?assertNotEqual(nomatch, binary:match(First, ~"[HTML](/docs/html#limits)")),
    ?assertNotEqual(nomatch, binary:match(First, b(["[metrics](https://github.com/hegyessy/zev/blob/v", V, "/examples/metrics/README.md)"]))),
    Next = prepare(Root), ?assertEqual(First, read(Page)),
    README = read(filename:join(Root, "README.md")),
    ?assert(binary:match(README, b(["[", Next, " release notes]"])) =/= nomatch),
    ?assertEqual(nomatch, binary:match(README, b(["[", V, " release notes]"]))), docs(Root)
end).

version_selection(_) -> fixture(fun(Root) -> zev_tool_files:temporary(fun(Work) ->
    Plain = alpha_fixture(Root),
    FeatureVersion = zev_release_files:next_version(Plain, feature),
    BreakingVersion = zev_release_files:next_version(Plain, breaking),
    FixVersion = zev_release_files:next_version(Plain, fix),
    Previous = zev_release_metadata:current_version(Root), Sha = git_fixture(Work, Root),
    Tag = b(["v", Previous]), git(Root, ["tag", Tag]), git(Root, ["push", "origin", Tag]),
    {Plain, _} = zev_release:select_version(#{}, Root, <<>>),
    %% The first plain release establishes the baseline without back-labelling alpha PRs.
    zev_release_metadata:update(Root, Plain),
    zev_release:commit_paths(#{}, Root, ["."], "Plain baseline"),
    PlainTag = b(["v", Plain]),
    git(Root, ["tag", PlainTag]), git(Root, ["push", "origin", PlainTag]),
    ok = zev_tool_files:write(filename:join(Root, "change"), <<"feature\n">>),
    zev_release:commit_paths(#{}, Root, ["change"], "Feature"),
    Feature = git(Root, ["rev-parse", "HEAD"]),
    ok = file:write_file(filename:join(Root, "change"), <<"breaking\n">>),
    zev_release:commit_paths(#{}, Root, ["change"], "Breaking change"),
    Breaking = git(Root, ["rev-parse", "HEAD"]),
    PR = fun(N, Labels) -> #{<<"number">> => N, <<"base">> => #{<<"ref">> => <<"main">>},
        <<"merged_at">> => <<"now">>, <<"labels">> => [#{<<"name">> => Label} || Label <- Labels]} end,
    Select = fun(FeatureLabels, BreakingLabels) ->
        #{api => fun(E, _) ->
            case string:find(E, s(Feature)) of
                nomatch -> ?assert(string:find(E, s(Breaking)) =/= nomatch), [PR(2, BreakingLabels)];
                _ -> [PR(1, FeatureLabels)]
            end
        end}
    end,
    {BreakingVersion, Explanation} = zev_release:select_version(
        Select([<<"release:feature">>], [<<"release:breaking">>]), Root, <<>>),
    ?assert(binary:match(Explanation, <<"#1">>) =/= nomatch),
    ?assert(binary:match(Explanation, <<"#2">>) =/= nomatch),
    {FixVersion, _} = zev_release:select_version(
        Select([<<"release:fix">>], [<<"release:internal">>]), Root, <<>>),
    [rejects(fun() -> zev_release:select_version(C, Root, <<>>) end) || C <- [
        Select([], [<<"release:fix">>]),
        Select([<<"release:fix">>, <<"release:feature">>], [<<"release:fix">>]),
        Select([<<"release:internal">>], [<<"release:internal">>]),
        #{api => fun(_, _) -> [] end},
        #{api => fun(_, _) -> [(PR(1, [<<"release:fix">>]))#{<<"merged_at">> => null}] end}]],
    %% Rebase merges may associate several first-parent commits with the same PR.
    {FeatureVersion, Once} = zev_release:select_version(
        #{api => fun(_, _) -> [PR(3, [<<"release:feature">>])] end}, Root, <<>>),
    ?assertEqual(2, length(binary:split(Once, <<"#3">>, [global]))),
    {<<"1.0.0">>, _} = zev_release:select_version(#{}, Root, <<"1.0.0">>),
    git(Root, ["tag", "-d", PlainTag]), git(Root, ["push", "origin", b([":refs/tags/", PlainTag])]),
    rejects(fun() -> zev_release:select_version(#{}, Root, <<>>) end),
    ?assertEqual(Sha, zev_release:remote_sha(#{}, Root, ["refs/tags/", Tag]))
end) end).

automatic_preparation(_) -> fixture(fun(Root) -> zev_tool_files:temporary(fun(Work) ->
    Plain = alpha_fixture(Root), Branch = b(["release/v", Plain]),
    Previous = zev_release_metadata:current_version(Root), git_fixture(Work, Root),
    Tag = b(["v", Previous]), git(Root, ["tag", Tag]), git(Root, ["push", "origin", Tag]),
    put(candidate, undefined), put(create_attempts, 0),
    C = #{api => fun(_, _) -> case get(candidate) of undefined -> []; PR -> [PR] end end,
        checkout => fun("hegyessy/zev", "main", F) -> git(Root, ["checkout", "main"]), F(Root) end,
        command => fun(Args, D, O) -> case Args of
            ["gh", "pr", "create" | _] ->
                ?assert(lists:member("release:internal", Args)),
                [Body | _] = lists:nthtail(index("--body-file", Args), Args),
                ?assert(binary:match(read(Body), <<"Promote">>) =/= nomatch),
                ?assert(binary:match(read(Body), ~"Merging does not start a workflow") =/= nomatch),
                ?assert(binary:match(read(Body), ~"scripts/release validate") =/= nomatch),
                Attempts = get(create_attempts)+1, put(create_attempts, Attempts),
                case Attempts of
                    1 -> error({release, <<"Simulated interruption after the branch push">>});
                    _ -> put(candidate, #{<<"number">> => 1, <<"html_url">> => <<"candidate">>,
                        <<"head">> => #{<<"ref">> => Branch,
                            <<"repo">> => #{<<"full_name">> => <<"hegyessy/zev">>}}}), success()
                end;
            _ -> zev_release:command(#{}, Args, D, O) end end},
    rejects(fun() -> zev_release:prepare(C, <<>>) end),
    ?assertEqual(1, get(create_attempts)),
    ?assertEqual(Plain, zev_release_metadata:check(Root)),
    Notes = filename:join(Root, ".release/notes.md"),
    ok = file:write_file(Notes, <<"\nReviewed compatibility notes.\n">>, [append]),
    zev_release:commit_paths(#{}, Root, [".release/notes.md"], "Maintainer edits"),
    git(Root, ["push", "origin", "HEAD"]), Before = read(Notes),
    zev_release:prepare(C, <<>>), zev_release:prepare(C, <<>>),
    ?assertEqual(2, get(create_attempts)), ?assertEqual(Before, read(Notes)),
    ?assertEqual(git(Root, ["rev-parse", "HEAD"]), zev_release:remote_sha(#{}, Root, b(["refs/heads/", Branch]))),
    rejects(fun() -> zev_release:prepare(C, zev_release_files:next_version(Plain, feature)) end), docs(Root)
end) end).

index(Value, Values) -> length(lists:takewhile(fun(V) -> V =/= Value end, Values)) + 1.

plain_release(_) -> fixture(fun(Root) ->
    Baseline = alpha_fixture(Root), zev_release_files:prepare(Root, Baseline),
    Previous = zev_release_metadata:current_version(Root),
    Plain = zev_release_files:next_version(Previous, fix),
    Protected = [{P, read(P)} || P <- filelib:wildcard(filename:join(Root, "docs/site/priv/views/docs/history/*"))],
    Changelog = filename:join(Root, "CHANGELOG.md"),
    ok = file:write_file(Changelog, binary:replace(read(Changelog), <<"## Unreleased\n">>, <<"## Unreleased\n\n- A compatible plain-version fix.\n">>)),
    zev_release_files:prepare(Root, Plain),
    ?assertEqual(Plain, zev_release_metadata:check(Root)),
    ?assertEqual(Previous, maps:get(<<"previous_version">>, zev_release_files:read_plan(Root))),
    [?assertEqual(Bytes, read(P)) || {P, Bytes} <- Protected],
    docs(Root),
    zev_tool_files:temporary(fun(Work) ->
        Sha = git_fixture(Work, Root),
        PR = #{<<"merged">> => true, <<"base">> => #{<<"ref">> => <<"main">>},
            <<"head">> => #{<<"sha">> => <<"reviewed">>, <<"ref">> => b(["release/v", Plain]),
                <<"repo">> => #{<<"full_name">> => <<"hegyessy/zev">>}}, <<"merge_commit_sha">> => Sha},
        C = #{checkout => fun(_, Ref, F) -> ?assertEqual(Sha, Ref), F(Root) end,
            api => fun(E, _) -> case E of
                "repos/hegyessy/zev/pulls/1" -> PR;
                _ -> ?assertEqual("repos/hegyessy/zev/releases/tags/v" ++ s(Plain), E), undefined end end,
            tools => fun fake_tools/2, check => fun(R, _, _, _) ->
                ?assertEqual(Sha, git(R, ["rev-parse", "HEAD"])), ok end,
            packages => fun(publish, _, _) -> 33 end,
            command => fun(Args, D, O) -> case Args of
                ["gh", "release", "create" | _] -> ?assertNot(lists:member("--prerelease", Args)), success();
                _ -> zev_release:command(#{}, Args, D, O) end end},
        zev_release:publish(C, 1)
    end)
end).
empty_changes(_) -> fixture(fun(Root) ->
    ok = file:write_file(filename:join(Root, "CHANGELOG.md"), <<"# Changes\n\n## Unreleased\n\n## 0.0.1\n\n- Old.\n">>),
    Old = zev_release_metadata:current_version(Root),
    [begin rejects(fun() -> zev_release_files:prepare(Root, V) end),
        ?assertEqual(Old, zev_release_metadata:check(Root)),
        ?assertNot(filelib:is_file(filename:join(Root, ".release/plan.json"))) end ||
        V <- [zev_release_metadata:next_version(Old), Old, <<"0.0.1">>]]
end).
invalid_plan(_) -> fixture(fun(Root) ->
    prepare(Root), Plan = zev_release_files:read_plan(Root), File = filename:join(Root, ".release/plan.json"),
    [begin ok = file:write_file(File, json:encode(maps:merge(Plan, Values))),
        rejects(fun() -> zev_release_files:read_plan(Root) end) end || Values <- [
        #{<<"notes">> => <<"../secret">>}, #{<<"version">> => <<"99.0.0">>}, #{<<"schema">> => 2}]],
    ok = file:delete(File), ok = file:make_symlink("notes.md", File),
    rejects(fun() -> zev_release_files:read_plan(Root) end)
end).
git_fixture(Work, Root) ->
    Remote = filename:join(Work, "remote.git"),
    zev_release:command(#{}, ["git", "init", "--bare", "-b", "main", Remote], Work, #{}),
    git(Root, ["init", "-q", "-b", "main"]), git(Root, ["remote", "add", "origin", Remote]),
    git(Root, ["config", "user.name", "Release test"]), git(Root, ["config", "user.email", "test@example.invalid"]),
    zev_release:commit_paths(#{}, Root, ["."], "Baseline"), git(Root, ["push", "-u", "origin", "main"]),
    git(Root, ["rev-parse", "HEAD"]).
recovery(Fun) -> zev_tool_files:temporary(fun(Work) ->
    Root = filename:join(Work, "work"), ok = file:make_dir(Root),
    ok = zev_tool_files:write(filename:join(Root, "pin"), <<"baseline\n">>),
    Fun(Root, git_fixture(Work, Root))
end).
immutable_tags(_) -> recovery(fun(Root, Sha) ->
    zev_release:ensure_tag(#{}, Root, <<"0.2.0">>, Sha), zev_release:ensure_tag(#{}, Root, <<"0.2.0">>, Sha),
    rejects(fun() -> zev_release:ensure_tag(#{}, Root, <<"0.2.0">>, b(lists:duplicate(40, $0))) end),
    ?assertEqual(Sha, zev_release:remote_sha(#{}, Root, "refs/tags/v0.2.0")),
    git(Root, ["tag", "-a", "v0.3.0", "-m", "Annotated", Sha]), git(Root, ["push", "origin", "refs/tags/v0.3.0"]),
    zev_release:ensure_tag(#{}, Root, <<"0.3.0">>, Sha)
end).
fake_tools(_, _) -> #{otp => ~"28", browser => ~"fixture"}.
checks() -> lists:reverse(put(checks, [])).
record(Name) -> put(checks, [Name | get(checks)]), ok.

release_pr(V, Sha) ->
    #{~"merged" => true, ~"base" => #{~"ref" => ~"main"}, ~"merge_commit_sha" => Sha,
        ~"head" => #{~"ref" => b(["release/v", V]), ~"repo" => #{~"full_name" => ~"hegyessy/zev"}}}.

candidate_reuse(_) -> fixture(fun(Root) -> zev_tool_files:temporary(fun(Work) ->
    V = prepare(Root), Reviewed = git_fixture(Work, Root),
    put(checks, []),
    C = #{project => Root, tools => fun fake_tools/2, check => fun(_, Name, Args, #{env := Env}) ->
        ?assertEqual(false, proplists:get_value("ZEV_TEST_BROWSERS", Env)),
        ?assertEqual(false, proplists:get_value("DOCS_STATIC", Env)),
        case Name of
            "durable" -> ?assertEqual("chromium,webkit", lists:last(Args));
            "content" -> ?assertEqual("--collections", lists:last(Args));
            _ -> ok
        end,
        record(Name)
    end},
    zev_release:validate(C, Root, false),
    All = checks(), ?assertEqual(15, length(All)), ?assertNot(lists:member("user-guides", All)),
    ?assert(lists:member("distribution", All)),
    Dir = filename:join([Root, "_build/release-evidence", s(V)]),
    %% Every map uses the same key order independently of module load order.
    Receipt = read(filename:join(Dir, "automation.json")),
    Ordered = fun(M, F) when is_map(M) -> json:encode_key_value_list(lists:sort(maps:to_list(M)), F);
        (X, F) -> json:encode_value(X, F) end,
    ?assertEqual(Receipt, iolist_to_binary([json:encode(json:decode(Receipt), Ordered), "\n"])),
    git(Root, ["commit", "--allow-empty", "-m", "Merge an identical tree"]),
    git(Root, ["push", "origin", "main"]),
    Merged = git(Root, ["rev-parse", "HEAD"]), ?assertNotEqual(Reviewed, Merged),
    Other = filename:join(Work, "merged"),
    zev_release:command(#{}, ["git", "clone", "-q", filename:join(Work, "remote.git"), Other], Work, #{}),
    Publish = C#{checkout => fun(_, _, F) -> F(Other) end,
        api => fun(_, false) -> release_pr(V, Merged);
            (_, true) -> #{~"draft" => false, ~"prerelease" => binary:match(V, ~"-") =/= nomatch, ~"html_url" => ~"published"}
        end, packages => fun(publish, _, _) -> 33 end},
    zev_release:publish(Publish, 1), ?assertEqual([], checks()),
    ?assertEqual(Merged, zev_release:remote_sha(#{}, Root, ["refs/tags/v", V])),
    Stale = filename:join(Root, "tools/integration/src/zev_release.erl"),
    Original = read(Stale), ok = file:write_file(Stale, ~"stale publisher"),
    rejects(fun() -> zev_release:publish(Publish, 1) end),
    ok = file:write_file(Stale, Original),
    git(Root, ["checkout", "--detach", Reviewed]),
    rejects(fun() -> zev_release:validate(C, Root, true) end),
    git(Root, ["checkout", "main"]),
    ok = file:delete(filename:join(Dir, "docs-browser.json")),
    ok = file:write_file(filename:join(Dir, "metadata.json"), ~"{"),
    ok = file:write_file(filename:join(Dir, "installed.json"), json:encode(#{status => passed})),
    zev_release:publish(Publish, 1), ?assertEqual(["metadata","installed","docs-browser"], checks()),
    Dirty = filename:join(Root, "untracked"),
    ok = file:write_file(Dirty, ~"local edit"),
    rejects(fun() -> zev_release:validate(C, Root, false) end), ?assertEqual([], checks()),
    ok = file:delete(Dirty),
    Interrupted = C#{force => true, check => fun(_, "metadata", _, _) -> error({release, ~"interrupted"});
        (_, Name, _, _) -> record(Name) end},
    rejects(fun() -> zev_release:validate(Interrupted, Root, false) end),
    ?assertEqual(["automation"], checks()),
    zev_release:validate(C, Root, false), ?assertEqual(tl(All), checks()),
    Changed = C#{tools => fun(_, _) -> #{otp => ~"changed"} end},
    zev_release:validate(Changed, Root, false), ?assertEqual(All, checks()),
    ok = file:write_file(filename:join(Root, "rebar.lock"), ~"\n", [append]),
    zev_release:commit_paths(#{}, Root, ["rebar.lock"], "Different dependency input"),
    zev_release:validate(Changed, Root, false), ?assertEqual(All, checks()),
    Writes = C#{check => fun(_, _, _, _) -> file:write_file(Dirty, ~"changed mid-check") end},
    rejects(fun() -> zev_release:validate(Writes, Root, false) end),
    ?assertNot(filelib:is_file(filename:join(Dir, "automation.json"))),
    ok = file:delete(Dirty),
    zev_release:validate(C, Other, true),
    Published = checks(), ?assertEqual(3, length(Published)),
    ok = file:write_file(Stale, ~"\n%% Follow-up tooling fix\n", [append]),
    rejects(fun() -> zev_release:validate(C, Other, true) end),
    zev_release:commit_paths(#{}, Root, ["tools/integration/src/zev_release.erl"], "Fix tooling"),
    zev_release:validate(C, Other, true), ?assertEqual(Published, checks()),
    zev_release:validate(C, Other, true), ?assertEqual([], checks()),
    rejects(fun() -> zev_release:publish(Publish, 1) end)
end) end).

publication_retry(_) -> fixture(fun(Root) ->
    alpha_fixture(Root),
    V = prepare(Root), zev_tool_files:temporary(fun(Work) ->
        Sha = git_fixture(Work, Root), put(attempts, 0), put(published, false), put(validated, false),
        Head = #{<<"sha">> => <<"reviewed-head">>, <<"ref">> => b(["release/v", V]),
            <<"repo">> => #{<<"full_name">> => <<"hegyessy/zev">>}},
        PR = #{<<"merged">> => true, <<"base">> => #{<<"ref">> => <<"main">>}, <<"head">> => Head, <<"merge_commit_sha">> => Sha},
        API = fun(E, _) -> case E of
            "repos/hegyessy/zev/pulls/1" -> PR;
            _ -> ?assert(lists:prefix("repos/hegyessy/zev/releases/tags/", E)),
                case get(published) of false -> undefined; true -> #{<<"draft">> => false,
                    <<"prerelease">> => true, <<"html_url">> => <<"published">>} end end end,
        C = #{api => API, checkout => fun("hegyessy/zev", Ref, F) -> ?assertEqual(Sha, Ref), F(Root) end,
            tools => fun fake_tools/2, check => fun(R, _, _, _) ->
                ?assertEqual(Sha, git(R, ["rev-parse", "HEAD"])), put(validated, true), ok end,
            %% Packages follow the verified tag and precede the announcement.
            packages => fun(publish, R, Version) ->
                ?assertEqual(Sha, zev_release:remote_sha(#{}, R, ["refs/tags/v", Version])),
                ?assertEqual(false, get(published) andalso get(attempts) < 2), 33 end,
            command => fun(Args, D, O) -> case Args of
                ["gh", "release", "create" | _] ->
                    ?assert(get(validated)),
                    N = get(attempts) + 1, put(attempts, N),
                    ?assert(lists:member("--verify-tag", Args)), ?assert(lists:member("--prerelease", Args)),
                    case N of 1 -> error({release, <<"Simulated API interruption">>}); _ -> put(published, true), success() end;
                _ -> zev_release:command(#{}, Args, D, O) end end},
        %% A premature zero exit cannot create evidence, a tag or a release.
        Failing = C#{check => fun(R, Name, _, _) ->
            Previous = os:getenv("RELEASE_LOG_DIR"),
            true = os:putenv("RELEASE_LOG_DIR", filename:join(R, "_build/release-logs")),
            try zev_release_runner:run(R, Name, ["sh", "-c", "exit 0"], #{completion => ~"finished"})
            after restore_env("RELEASE_LOG_DIR", Previous) end
        end},
        rejects(fun() -> zev_release:publish(Failing, 1) end),
        ?assertEqual(undefined, zev_release:remote_sha(#{}, Root, ["refs/tags/v", V])),
        ?assertEqual(0, get(attempts)),
        ?assertEqual([], filelib:wildcard(filename:join(Root, "_build/release-evidence/*/*.json"))),
        rejects(fun() -> zev_release:publish(C, 1) end),
        ?assertEqual(Sha, zev_release:remote_sha(#{}, Root, ["refs/tags/v", V])),
        zev_release:publish(C, 1), zev_release:publish(C, 1), ?assertEqual(2, get(attempts)),
        put(published_checks, 0),
        Finish = C#{api => fun(E, O) -> case string:find(E, "/pulls?") of
            nomatch -> API(E, O);
            _ -> ?assert(get(published_checks) >= 3), ?assertEqual(0, get(published_checks) rem 3),
                [#{<<"merged_at">> => <<"now">>, <<"html_url">> => <<"already merged">>}] end end,
            check => fun(_, _, Args, _) -> ?assert(lists:member("--published", Args)),
                put(published_checks, get(published_checks)+1), ok end},
        zev_release:finish(Finish, 1), ?assertEqual(3, get(published_checks)),
        zev_release:finish(Finish, 1), ?assertEqual(3, get(published_checks)),
        git(Root, ["switch", "-c", "newer-plan"]),
        ok = file:write_file(filename:join(Root, ".release/plan.json"), <<"newer plan\n">>),
        zev_release:commit_paths(#{}, Root, [".release/plan.json"], "Newer plan"),
        git(Root, ["push", "origin", "HEAD:main"]), git(Root, ["checkout", "--detach", Sha]),
        rejects(fun() -> zev_release:publish(C, 1) end),
        rejects(fun() -> zev_release:finish(Finish, 1) end), ?assertEqual(3, get(published_checks))
    end)
end).
homebrew_retry(_) -> fixture(fun(Root) -> zev_tool_files:temporary(fun(Work) ->
    V = prepare(Root), Sha = git_fixture(Work, Root), zev_release:ensure_tag(#{}, Root, V, Sha),
    Tap = filename:join(Work, "followup"), InstalledTap = filename:join(Work, "installed tap"),
    Prefix = filename:join(Work, "installed CLI"), Cli = filename:join(Prefix, "bin/zev"),
    ok = zev_tool_files:write(filename:join(Tap, "Formula/zev.rb"),
        ~"  tag: \"v0.1.0\",\n  revision: \"old\"\n  version \"0.1.0\"\n"),
    ok = zev_tool_files:write(filename:join(Tap, "README.md"), ~"guides for 0.1.0"),
    TapRemote = filename:join(Work, "tap origin"), ok = file:make_dir(TapRemote), git_fixture(TapRemote, Tap),
    zev_release:command(#{}, ["git", "clone", "-q", filename:join(TapRemote, "remote.git"), InstalledTap], Work, #{}),
    put(merges, 0), put(checks, []), put(stop_at, "durable-published"),
    C = #{tools => fun fake_tools/2, api => fun(E, _) ->
        case E of
            "repos/hegyessy/zev/pulls/1" -> release_pr(V, Sha);
            "repos/hegyessy/zev/releases/tags/" ++ _ -> #{~"draft" => false, ~"html_url" => ~"release"};
            "repos/hegyessy/homebrew-tap/pulls/2" -> #{~"merged" => true};
            "repos/hegyessy/homebrew-tap/pulls?" ++ _ ->
                [#{~"number" => 2, ~"draft" => true, ~"state" => ~"open", ~"merged_at" => null, ~"html_url" => ~"tap"}]
        end end,
        checkout => fun("hegyessy/zev", _, F) -> F(Root); ("hegyessy/homebrew-tap", _, F) -> F(Tap) end,
        command => fun(Args, D, O) -> case Args of
            ["git" | _] -> zev_release:command(#{}, Args, D, O);
            ["brew", "--repo" | _] -> (success())#{stdout => b(InstalledTap)};
            ["brew", "--prefix" | _] -> (success())#{stdout => b(Prefix)};
            ["brew", "list" | _] -> case filelib:is_file(Cli) of true -> success(); false -> (success())#{status => 1} end;
            ["gh", "pr", "ready" | _] -> success();
            ["gh", "pr", "merge" | _] ->
                ?assertEqual(["--match-head-commit", get(tested)], lists:nthtail(length(Args)-2, Args)),
                ?assertEqual(git(Tap, ["rev-parse", "HEAD"]), get(tested)),
                put(merges, get(merges)+1), success()
        end end,
        check => fun(_, Name, Args, _) ->
            record(Name),
            case Name of
                "brew-install" ->
                    ?assert(lists:member("--build-from-source", Args)),
                    ok = zev_tool_files:write(Cli, ~"installed"),
                    file:write_file(filename:join(Prefix, "INSTALL_RECEIPT.json"), ~"receipt");
                "brew-cli" ->
                    ?assertEqual(Cli, lists:last(Args)),
                    put(tested, git(InstalledTap, ["rev-parse", "HEAD"]));
                _ -> ok
            end,
            case Name =:= get(stop_at) of true -> error({release, ~"interrupted"}); false -> ok end
        end},
    Retry = fun() ->
        rejects(fun() -> zev_release:finish(C, 1) end), ?assertEqual(0, get(merges)),
        ?assertEqual(~"main", git(InstalledTap, ["branch", "--show-current"])), checks()
    end,
    ?assertEqual(["distribution-published", "optional-published", "durable-published"], Retry()),
    put(stop_at, "brew-cli"),
    Brew = ["brew-install", "brew-test", "brew-cli"],
    ?assertEqual(["durable-published", "formula-syntax", "formula-style" | Brew], Retry()),
    ?assertEqual(["brew-cli"], Retry()),
    ok = file:write_file(Cli, ~"tampered"), ?assertEqual(Brew, Retry()),
    ok = file:write_file(filename:join(Tap, "README.md"), ~"edit", [append]),
    zev_release:commit_paths(#{}, Tap, ["README.md"], "Updated follow-up"),
    put(stop_at, none), zev_release:finish(C, 1),
    ?assertEqual(["formula-syntax", "formula-style" | Brew], checks()),
    ?assertEqual(1, get(merges))
end) end).

followup_retry(_) -> recovery(fun(Root, Sha) ->
    put(pr, undefined), put(creates, 0), put(merges, 0),
    API = fun(E, _) -> case string:find(E, "/pulls?") of
        nomatch -> #{<<"merged">> => true}; _ -> case get(pr) of undefined -> []; PR -> [PR] end end end,
    C = #{api => API, checkout => fun(_, _, F) -> F(Root) end,
        command => fun(Args, D, O) -> case Args of
            ["gh", "pr", "create" | _] -> ?assert(lists:member("--draft", Args)), put(creates, get(creates)+1),
                put(pr, #{<<"number">> => 2, <<"draft">> => true, <<"merged_at">> => null,
                    <<"state">> => <<"open">>, <<"html_url">> => <<"follow-up">>}), success();
            ["gh", "pr", "ready" | _] -> put(pr, (get(pr))#{<<"draft">> => false}), success();
            ["gh", "pr", "merge" | _] -> ?assert(lists:member("--match-head-commit", Args)),
                ?assertEqual(git(Root, ["rev-parse", "HEAD"]), lists:last(Args)),
                put(merges, get(merges)+1), put(pr, (get(pr))#{<<"merged_at">> => <<"now">>}), success();
            _ -> zev_release:command(#{}, Args, D, O) end end},
    Update = fun(R) -> file:write_file(filename:join(R, "pin"), Sha) end,
    Fail = fun(_, _) -> error({release, <<"Installation test failed">>}) end,
    Run = fun(Verify) -> zev_release:followup(C, "test/repo", "release/test", "Pin release", ["pin"], Update, Verify) end,
    rejects(fun() -> Run(Fail) end), ?assertEqual(0, get(merges)), ?assert(maps:get(<<"draft">>, get(pr))),
    ?assertNotEqual(undefined, zev_release:remote_sha(#{}, Root, "refs/heads/release/test")),
    Run(fun(_, _) -> ok end), Run(Fail), ?assertEqual(1, get(creates)), ?assertEqual(1, get(merges))
end).
logs_and_timeout(_) -> zev_tool_files:temporary(fun(Root) ->
    Logs = filename:join(Root, "release-logs"), Previous = os:getenv("RELEASE_LOG_DIR"),
    true = os:putenv("RELEASE_LOG_DIR", Logs),
    try
        zev_release:run_check(#{}, Root, "success", ["sh", "-c", "echo success"], #{completion => ~"success\n"}),
        rejects(fun() -> zev_release:run_check(#{}, Root, "failure", ["sh", "-c", "echo diagnostic >&2; exit 17"], #{completion => ~"done"}) end),
        rejects(fun() -> zev_release:run_check(#{}, Root, "timeout", ["sh", "-c", "echo $$; sleep 30"], #{timeout => 200, completion => ~"done"}) end),
        ?assertEqual(<<"success\n">>, read(filename:join(Logs, "success.log"))),
        ?assertEqual(<<"diagnostic\n">>, read(filename:join(Logs, "failure.log"))),
        Pid = string:trim(read(filename:join(Logs, "timeout.log"))),
        ?assert(Pid =/= <<>>), #{status := Status} = zev_release:command(#{}, ["/bin/kill", "-0", Pid], Root, #{check => false}),
        ?assertNotEqual(0, Status)
    after
        restore_env("RELEASE_LOG_DIR", Previous)
    end
end).
docs(Root) -> zev_release:command(#{}, ["escript", "scripts/check_docs"], Root, #{}).
git(Root, Args) -> zev_release:git(#{}, Root, Args).
read(P) -> zev_tool_files:read(P).
b(S) -> unicode:characters_to_binary(S).
s(S) -> unicode:characters_to_list(S).
success() -> #{status => 0, stdout => <<>>, stderr => <<>>, output => <<>>}.
rejects(Fun) -> try Fun(), error(expected_rejection) catch error:{release, _} -> ok end.
restore_env(Name, false) -> os:unsetenv(Name);
restore_env(Name, Value) -> os:putenv(Name, Value).
