%% GitHub is the recovery state. Callbacks replace only external boundaries in tests.
-module(zev_release).
-export([main/2, load_metadata/1, command/4, git/3, api/3, checkout/4,
    find_pr/3, remote_sha/3, create_pr/6, commit_paths/4, prepare/2, select_version/3,
    release_checkout/3, ensure_tag/4, publish/2,
    run_check/5, validate/3, followup/7, finish/2, doctor/2]).

-define(REPO, "hegyessy/zev").
-define(TAP, "hegyessy/homebrew-tap").
-define(REGISTRY, "hegyessy/zev-registry").
-define(PLAN, ".release/plan.json").

main(Root, Args) ->
    load_metadata(Root),
    case Args of
        ["prepare"] -> prepare(#{}, <<>>);
        ["prepare", V] -> prepare(#{}, b(V));
        ["publish", "--pr", N | Flags] -> publish(options(Root, Flags), number(N));
        ["finish", "--pr", N | Flags] -> finish(options(Root, Flags), number(N));
        ["validate", "--published" | Flags] -> validate(options(Root, Flags), Root, true);
        ["validate" | Flags] -> validate(options(Root, Flags), Root, false);
        ["doctor"] -> doctor(#{}, Root);
        _ -> fail("Usage: release prepare [VERSION] | publish --pr N [--force] | finish --pr N [--force] | validate [--published] [--force] | doctor")
    end.
options(Root, []) -> #{project => Root};
options(Root, ["--force"]) -> #{project => Root, force => true};
options(_, _) -> fail("Expected only an optional trailing --force").
number(N) -> I = list_to_integer(N), require(I > 0, "PR number must be positive"), I.
load_metadata(Root) ->
    {ok, zev_release_metadata, Beam} = compile:file(filename:join(Root, "tools/src/zev_release_metadata.erl"), [binary]),
    {module, zev_release_metadata} = code:load_binary(zev_release_metadata, "zev_release_metadata.erl", Beam), ok.

command(C, Args, Cwd, Options) ->
    Result = case maps:find(command, C) of
        {ok, Fun} -> Fun(Args, Cwd, Options);
        error -> zev_tool_process:capture([s(A) || A <- Args],
            #{cwd => Cwd, env => maps:get(env, Options, [])}, maps:get(timeout, Options, 180000))
    end,
    #{status := Status, output := Output} = Result,
    require(Status =:= 0 orelse not maps:get(check, Options, true),
        io_lib:format("Command failed: ~tp (~tp)~n~ts", [Args, Status, Output])),
    Result.
git(C, Root, Args) -> string:trim(maps:get(stdout, command(C, ["git" | Args], Root, #{}))).
api(C, Endpoint, Optional) ->
    case maps:find(api, C) of
        {ok, Fun} -> Fun(Endpoint, Optional);
        error ->
            #{status := Status, stdout := Out, stderr := Err} = command(C, ["gh", "api", Endpoint], cwd(), #{check => false}),
            case Status of
                0 -> json:decode(Out);
                _ -> case Optional andalso binary:match(Err, <<"HTTP 404">>) =/= nomatch of
                    true -> undefined;
                    false -> fail(["GitHub request failed: ", Endpoint, "\n", Err])
                end
            end
    end.
checkout(C, Repository, Ref, Fun) ->
    case maps:find(checkout, C) of
        {ok, Checkout} -> Checkout(Repository, Ref, Fun);
        error -> zev_tool_files:temporary(fun(Work) ->
            Root = filename:join(Work, "repo"),
            command(C, ["git", "clone", "--quiet", "https://github.com/" ++ Repository ++ ".git", Root], Work, #{}),
            git(C, Root, ["checkout", "--detach", Ref]),
            git(C, Root, ["config", "user.name", "Ze’ev releases"]),
            git(C, Root, ["config", "user.email", "releases@users.noreply.github.com"]),
            Fun(Root)
        end)
    end.
find_pr(C, Repository, Branch) ->
    Query = uri_string:compose_query([{"state", "all"}, {"head", hd(string:split(Repository, "/")) ++ ":" ++ s(Branch)},
        {"base", "main"}, {"per_page", "100"}]),
    case api(C, "repos/" ++ Repository ++ "/pulls?" ++ Query, false) of
        [] -> undefined;
        [PR] -> PR;
        _ -> fail(["Multiple PRs use ", Branch, "; resolve before retrying"])
    end.
remote_sha(C, Root, Ref) ->
    Lines = binary:split(git(C, Root, ["ls-remote", "origin", Ref, [Ref, "^{}"]]), <<"\n">>, [global, trim_all]),
    Refs = maps:from_list([begin [Sha, Name] = string:lexemes(Line, " \t"), {Name, Sha} end || Line <- Lines]),
    maps:get(b([Ref, "^{}"]), Refs, maps:get(b(Ref), Refs, undefined)).
create_pr(C, Repository, Branch, Title, Body, Draft) ->
    zev_tool_files:temporary(fun(Work) ->
        File = filename:join(Work, "body.md"), ok = zev_tool_files:write(File, b(Body)),
        command(C, ["gh", "pr", "create", "--repo", Repository, "--base", "main", "--head", Branch,
            "--title", Title, "--body-file", File] ++ flag(Draft, "--draft") ++
            case Repository of ?REPO -> ["--label", "release:internal"]; _ -> [] end, Work, #{})
    end),
    find_pr(C, Repository, Branch).
commit_paths(C, Root, Paths, Message) ->
    git(C, Root, ["add", "--" | Paths]),
    case git(C, Root, ["diff", "--cached", "--name-only"]) of
        <<>> -> false;
        _ -> git(C, Root, ["commit", "-m", Message]), true
    end.

prepare(C, Requested) ->
    case automatic(Requested) of true -> ok; false -> zev_release_files:version_key(Requested) end,
    Open = [PR || #{<<"head">> := #{<<"ref">> := Ref,
        <<"repo">> := #{<<"full_name">> := <<?REPO>>}}} = PR <-
        pages(C, "repos/" ++ ?REPO ++ "/pulls?state=open&base=main", 1),
        string:prefix(Ref, <<"release/v">>) =/= nomatch],
    case Open of
        [#{<<"head">> := #{<<"ref">> := Ref}, <<"html_url">> := URL}] ->
            require(automatic(Requested) orelse Ref =:= b(["release/v", Requested]),
                ["Finish the existing release PR first: ", URL]),
            summary(["Release PR already exists; preserving its edits: ", URL]);
        [] -> checkout(C, ?REPO, "main", fun(Root) ->
            {V, Selection} = select_version(C, Root, Requested), Branch = s(["release/v", V]),
            require(find_pr(C, ?REPO, Branch) =:= undefined,
                "This release PR already exists or is closed; use its original PR to recover"),
            require(remote_sha(C, Root, ["refs/tags/v", V]) =:= undefined, "This tag already exists; releases never move tags"),
            case remote_sha(C, Root, ["refs/heads/", Branch]) of
                undefined ->
                    git(C, Root, ["switch", "-c", Branch]),
                    zev_release_files:prepare(Root, V),
                    command(C, ["escript", filename:join(Root, "scripts/check_docs")], Root, #{}),
                    commit_paths(C, Root, [".release", "apps", "docs", "README.md", "CHANGELOG.md"], ["Prepare release ", V]),
                    git(C, Root, ["push", "origin", Branch]);
                _ ->
                    git(C, Root, ["checkout", Branch]),
                    #{<<"version">> := V} = zev_release_files:read_plan(Root)
            end,
            PR = create_pr(C, ?REPO, Branch, ["Release ", V],
                ["Prepare coordinated release `", V, "`.\n\n",
                 Selection, "\n\n",
                 "Review `.release/notes.md`, the changelog, generated release page, and current guide wording. ",
                 "Add any compatibility or minimum-runtime changes before merging. ",
                 "Run `escript scripts/release validate` locally before merging.\n\n",
                 "Merging does not start a workflow or publish a release. ",
                 "After merging, run `escript scripts/release publish --pr NUMBER` locally; ",
                 "it validates the merged commit before tagging. ",
                 "Then run `escript scripts/release finish --pr NUMBER` for published-tag installation tests ",
                 "and the tested Homebrew follow-up PR. ",
                 "Retry those commands with this same PR number if interrupted.\n"], false),
            summary(["Review the release PR: ", maps:get(<<"html_url">>, PR)])
        end);
        _ -> fail("Multiple release PRs are open; finish or resolve them before preparing another")
    end.

automatic(<<>>) -> true;
automatic(<<"auto">>) -> true;
automatic(_) -> false.

%% Keep the chosen version and its explanation together on the reviewed PR.
select_version(C, Root, Requested) ->
    case automatic(Requested) of
        false -> {Requested, <<"Version explicitly selected by the maintainer.">>};
        true ->
            Previous = zev_release_metadata:check(Root), Tag = b(["v", Previous]),
            Sha = remote_sha(C, Root, ["refs/tags/", Tag]),
            require(Sha =/= undefined, ["Publish and finish release ", Tag, " before preparing the next release"]),
            require(git(C, Root, ["rev-parse", [Tag, "^{commit}"]]) =:= Sha,
                "Local and published release tags differ; inspect the release history"),
            #{status := Status} = command(C, ["git", "merge-base", "--is-ancestor", Sha, "HEAD"], Root, #{check => false}),
            require(Status =:= 0, "The previous release is not an ancestor of this checkout"),
            case zev_release_files:version_key(Previous) of
                {_, _, _, false, _} ->
                    V = zev_release_files:next_version(Previous, internal),
                    {V, b(["Promote `", Previous, "` to plain `", V,
                        "`. This establishes the initial development baseline; earlier PRs do not need release labels."])};
                _ ->
                    Commits = string:lexemes(git(C, Root, ["rev-list", "--first-parent", [Sha, "..HEAD"]]), "\n"),
                    PRs = lists:ukeysort(1, [{maps:get(<<"number">>, PR), PR} || Commit <- Commits,
                        PR <- [merged_pr(C, Commit)]]),
                    Impacts = [{zev_release_files:impact(PR), PR} || {_, PR} <- PRs],
                    Ranked = [{impact_rank(Kind), Kind} || {Kind, _} <- Impacts],
                    {_, Impact} = lists:max([{0, internal} | Ranked]),
                    V = zev_release_files:next_version(Previous, Impact),
                    {V, b(["Selected automatically from `", Tag, "` using reviewed release-impact labels:\n",
                        [["- #", integer_to_list(maps:get(<<"number">>, PR)), " — release:", atom_to_list(Kind), "\n"] ||
                            {Kind, PR} <- Impacts]])}
            end
    end.

merged_pr(C, Commit) ->
    PRs = pages(C, "repos/" ++ ?REPO ++ "/commits/" ++ s(Commit) ++ "/pulls", 1),
    case [PR || #{<<"base">> := #{<<"ref">> := <<"main">>}, <<"merged_at">> := Merged} = PR <- PRs,
            is_binary(Merged)] of
        [PR] -> PR;
        _ -> fail(["Commit ", Commit,
            " needs one merged PR into main for automatic version selection. Review it and use an explicit version for direct commits."])
    end.

impact_rank(internal) -> 0;
impact_rank(fix) -> 1;
impact_rank(feature) -> 2;
impact_rank(breaking) -> 3.

pages(C, Endpoint, Page) ->
    Separator = case string:find(Endpoint, "?") of nomatch -> "?"; _ -> "&" end,
    Items = api(C, Endpoint ++ Separator ++ "per_page=100&page=" ++ integer_to_list(Page), false),
    case length(Items) of 100 -> Items ++ pages(C, Endpoint, Page + 1); _ -> Items end.
release_checkout(C, N, Fun) ->
    PR = api(C, "repos/" ++ ?REPO ++ "/pulls/" ++ integer_to_list(N), false),
    case PR of
        #{<<"merged">> := true, <<"base">> := #{<<"ref">> := <<"main">>},
          <<"head">> := #{<<"repo">> := #{<<"full_name">> := <<?REPO>>}}} -> ok;
        _ -> fail("Publication requires a merged same-repository release PR into main")
    end,
    Sha = maps:get(<<"merge_commit_sha">>, PR),
    checkout(C, ?REPO, Sha, fun(Root) ->
        require(git(C, Root, ["rev-parse", "HEAD"]) =:= Sha, "Checkout differs from the merged release commit"),
        #{status := Status} = command(C, ["git", "merge-base", "--is-ancestor", "HEAD", "origin/main"], Root, #{check => false}),
        require(Status =:= 0, "Release commit is not on main"),
        Plan = zev_release_files:read_plan(Root),
        require(maps:get(<<"ref">>, maps:get(<<"head">>, PR)) =:= b(["release/v", maps:get(<<"version">>, Plan)]),
            "Release branch and plan do not agree"), Fun(Root, Plan, PR)
    end).
ensure_tag(C, Root, V, Sha) ->
    Ref = s(["refs/tags/v", V]),
    case remote_sha(C, Root, Ref) of
        undefined -> git(C, Root, ["tag", ["v", V], Sha]), git(C, Root, ["push", "origin", Ref]);
        Sha -> ok;
        _ -> fail(["Tag v", V, " already points at another commit; refusing to move it"])
    end,
    require(remote_sha(C, Root, Ref) =:= Sha, "Published tag verification failed").
publish(C, N) -> release_checkout(C, N, fun(Root, Plan, PR) ->
    V = maps:get(<<"version">>, Plan), Sha = maps:get(<<"merge_commit_sha">>, PR),
    current_plan(C, Root, "Main has a different release plan; refusing an obsolete publication"),
    validate(C#{expected => Sha}, Root, false),
    ensure_tag(C, Root, V, Sha),
    %% Announce a release only once its packages can be installed.
    Count = packages(C, publish, Root, V),
    summary([integer_to_list(Count), " packages are available from the registry at version ", V]),
    Pre = binary:match(V, <<"-">>) =/= nomatch,
    case api(C, s(["repos/", ?REPO, "/releases/tags/v", V]), true) of
        undefined ->
            command(C, ["gh", "release", "create", ["v", V], "--repo", ?REPO, "--verify-tag",
                "--title", ["Ze’ev ", V], "--notes-file", filename:join(Root, ".release/notes.md")] ++ flag(Pre, "--prerelease"), Root, #{}),
            summary(["Published https://github.com/", ?REPO, "/releases/tag/v", V]);
        Release ->
            require(maps:get(<<"draft">>, Release) =:= false andalso maps:get(<<"prerelease">>, Release) =:= Pre,
                "Existing release has incompatible draft/prerelease settings"),
            summary(["Release already published: ", maps:get(<<"html_url">>, Release)])
    end
end).
packages(C, Action, Root, V) ->
    case {maps:find(packages, C), Action} of
        {{ok, Fun}, _} -> Fun(Action, Root, V);
        {error, check} -> zev_release_packages:check(Root);
        {error, publish} -> zev_release_packages:publish(C, Root, V)
    end.
current_plan(C, Root, Message) -> require(git(C, Root, ["show", "origin/main:" ++ ?PLAN]) =:=
    string:trim(zev_tool_files:read(filename:join(Root, ?PLAN))), Message).

run_check(C, Root, Name, Args, Options0) ->
    %% Keep each scenario's browser matrix and live docs assertions even if
    %% the maintainer narrowed an earlier standalone run in this shell.
    Options = Options0#{env => [{"ZEV_TEST_BROWSERS", false}, {"DOCS_STATIC", false} |
        maps:get(env, Options0, [])]},
    case maps:find(check, C) of
        {ok, Fun} -> Fun(Root, Name, Args, Options);
        error ->
            Logs = filename:join(maps:get(project, C, Root), "_build/release-logs"),
            zev_release_runner:run(Root, Name, Args, Options#{log_dir => Logs})
    end.

validate(C, Root, true) ->
    #{~"version" := V} = zev_release_files:read_plan(Root),
    Sha = git(C, Root, ["rev-parse", "HEAD"]),
    require(remote_sha(C, Root, ["refs/tags/v", V]) =:= Sha,
        "Publish and verify the immutable release tag before checking published packages"),
    Checks = [{"distribution-published", ["escript", "scripts/test_distribution", "--published"]},
        {"optional-published", ["escript", "scripts/test_optional_install", "--published"]},
        {"durable-published", ["escript", "scripts/test_durable_sessions", "--published", "--browsers", "chromium,webkit"]}],
    zev_release_evidence:run(C, Root, published, #{revision => Sha}, steps(C, Root, Checks));
validate(C, Root, false) ->
    Checks = [{"automation", ["escript", "scripts/test_release_automation"]},
        {"metadata", ["escript", "scripts/release_metadata", "--check"]},
        {"metadata-tests", ["escript", "scripts/release_metadata", "--test"]},
        {"docs", ["escript", "scripts/check_docs"]}, {"eunit", ["rebar3", "eunit"]},
        {"installed", ["escript", "scripts/test_installed_cli"]},
        %% Distribution already exercises the user guides and the blog.
        {"distribution", ["escript", "scripts/test_distribution", "--integration"]},
        {"optional", ["escript", "scripts/test_optional_install"]},
        {"durable", ["escript", "scripts/test_durable_sessions", "--browsers", "chromium,webkit"]},
        {"content", ["escript", "scripts/test_content", "--collections"]}] ++
        [{s(binary:replace(b(Name), <<"_">>, <<"-">>, [global])), ["escript", "scripts/test_" ++ Name]} ||
            Name <- ["live", "assets", "asset_processing", "markdown"]],
    Compile = ["rebar3", "as", "test", "compile"],
    Browser = {"docs-browser", {Compile, zev_tool_browser:command(".", "docs_test.ts", ["-A"])},
        fun() -> docs_browser(C, Root, Compile) end},
    zev_release_evidence:run(C, Root, candidate, #{}, steps(C, Root, Checks) ++ [Browser]).

steps(C, Root, Checks) ->
    [{Name, Args, fun() -> run_check(C, Root, Name, Args, #{}) end} || {Name, Args} <- Checks].

docs_browser(#{check := _} = C, Root, _) ->
    run_check(C, Root, "docs-browser", zev_tool_browser:command(Root, "docs_test.ts", ["-A"]), #{});
docs_browser(C, Root, Compile) ->
    %% EUnit may have passed in a different checkout.
    ok = run_check(C, Root, "docs-compile", Compile, #{}),
    Port = zev_tool_http:free_port(), Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    Paths = lists:sort(filelib:wildcard(filename:join(Root, "_build/test/lib/*/ebin"))),
    Server = zev_tool_process:start(["erl", "-noshell", "-pa" | Paths] ++ ["-eval",
        "{ok,_}=zev:start(zev_docs, #{port => list_to_integer(os:getenv(\"PORT\"))}), timer:sleep(infinity)."],
        #{cwd => Root, env => [{"PORT", integer_to_list(Port)}]}),
    try
        Client = zev_tool_http:open(zev_release_docs),
        try
            zev_tool_process:until(Server, fun(_) -> zev_tool_http:get(Client, Base ++ "/docs/release-history") =/= <<>> end, 90000),
            run_check(C, Root, "docs-browser", zev_tool_browser:command(Root, "docs_test.ts", ["-A"]),
                #{env => zev_tool_browser:env([{"ZEV_TEST_BASE", Base}])})
        after zev_tool_http:close(Client) end
    after zev_tool_process:stop(Server) end.

followup(C, Repository, Branch, Title, Paths, Update, Verify) ->
    PR = find_pr(C, Repository, Branch),
    case PR of
        #{<<"merged_at">> := M, <<"html_url">> := URL} when M =/= null -> summary(["Already merged: ", URL]);
        #{<<"state">> := <<"closed">>} -> fail("Follow-up PR was closed without merging");
        _ -> checkout(C, Repository, "main", fun(Root) ->
            case remote_sha(C, Root, ["refs/heads/", Branch]) of
                undefined -> git(C, Root, ["switch", "-c", Branch]);
                _ ->
                    git(C, Root, ["switch", Branch]),
                    Changed = binary:split(git(C, Root, ["diff", "--name-only", "origin/main...HEAD"]), <<"\n">>, [global, trim_all]),
                    require(lists:all(fun(P) -> lists:member(s(P), Paths) end, Changed), "Follow-up branch contains unrelated changes"),
                    git(C, Root, ["merge", "--no-edit", "origin/main"])
            end,
            Update(Root), commit_paths(C, Root, Paths, Title),
            case git(C, Root, ["diff", "--name-only", "origin/main...HEAD"]) of
                <<>> -> summary([Title, ": main already contains the requested changes"]);
                _ ->
                    git(C, Root, ["push", "origin", Branch]),
                    Candidate = case PR of undefined -> create_pr(C, Repository, Branch, Title,
                        "Automated release follow-up. Exact published tag pins and installation tests are verified before this PR is marked ready and merged.\n", true); _ -> PR end,
                    Sha = git(C, Root, ["rev-parse", "HEAD"]), Verify(Root, Sha),
                    N = integer_to_list(maps:get(<<"number">>, Candidate)),
                    case maps:get(<<"draft">>, Candidate) of true -> command(C, ["gh", "pr", "ready", N, "--repo", Repository], Root, #{}); false -> ok end,
                    command(C, ["gh", "pr", "merge", N, "--repo", Repository, "--merge", "--match-head-commit", Sha], Root, #{}),
                    require(maps:get(<<"merged">>, api(C, "repos/" ++ Repository ++ "/pulls/" ++ N, false)),
                        "Follow-up PR is not merged; inspect repository merge requirements"),
                    summary(["Merged verified follow-up: ", maps:get(<<"html_url">>, Candidate)])
            end
        end)
    end.
finish(C, N) -> release_checkout(C, N, fun(Root, Plan, PR) ->
    V = maps:get(<<"version">>, Plan), Sha = maps:get(<<"merge_commit_sha">>, PR),
    current_plan(C, Root, "Main has a newer release plan; refusing stale follow-ups"),
    Release = api(C, s(["repos/", ?REPO, "/releases/tags/v", V]), false),
    require(maps:get(<<"draft">>, Release) =:= false, "Release is still a draft"),
    validate(C#{expected => Sha, invalidate => ["formula-syntax", "formula-style", "brew-install", "brew-test", "brew-cli"]},
        Root, true),
    TapBranch = s(["release/zev-v", V]),
    followup(C, ?TAP, TapBranch, ["Update Ze’ev to ", V], ["Formula/zev.rb", "README.md"],
        fun(Tap) -> zev_release_files:formula(Tap, V, Sha) end,
        fun(Tap, Candidate) -> homebrew_test(C, Tap, TapBranch, Candidate, Root, Sha) end),
    summary(["Release complete: ", maps:get(<<"html_url">>, Release)])
end).
homebrew_test(C, Root, Branch, Sha, ReleaseRoot, Revision) ->
    Env = [{"HOMEBREW_NO_AUTO_UPDATE", "1"}, {"HOMEBREW_NO_INSTALL_CLEANUP", "1"},
        {"HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK", "1"}, {"HOMEBREW_DEVELOPER", "1"}], Opts = #{env => Env},
    Context = #{revision => Revision, tap => Sha},
    Syntax = ["ruby", "-c", "Formula/zev.rb"],
    Style = ["brew", "style", "Formula/zev.rb"],
    zev_release_evidence:run(C, ReleaseRoot, homebrew, Context, [
        {"formula-syntax", Syntax, fun() -> run_check(C, Root, "formula-syntax", Syntax, #{}) end},
        {"formula-style", {Style, Opts}, fun() -> run_check(C, Root, "formula-style",
            ["brew", "style", filename:join(Root, "Formula/zev.rb")], Opts) end}]),
    TapResult = command(C, ["brew", "--repo", "hegyessy/tap"], Root, Opts#{check => false}),
    Tap = case maps:get(status, TapResult) =:= 0 andalso filelib:is_dir(s(string:trim(maps:get(stdout, TapResult)))) of
        true -> s(string:trim(maps:get(stdout, TapResult)));
        false -> command(C, ["brew", "tap", "hegyessy/tap", "https://github.com/" ++ ?TAP ++ ".git"], Root, Opts),
            s(string:trim(maps:get(stdout, command(C, ["brew", "--repo", "hegyessy/tap"], Root, Opts))))
    end,
    require(git(C, Tap, ["status", "--porcelain"]) =:= <<>>, "Installed Homebrew tap has local changes; refusing to replace them"),
    Original = case string:trim(maps:get(stdout, command(C, ["git", "symbolic-ref", "--short", "-q", "HEAD"], Tap, #{check => false}))) of
        <<>> -> git(C, Tap, ["rev-parse", "HEAD"]); B -> B end,
    try
        git(C, Tap, ["fetch", "origin", Branch]), git(C, Tap, ["checkout", "--detach", Sha]),
        VerifyTap = fun() ->
            require(git(C, Tap, ["rev-parse", "HEAD"]) =:= Sha andalso git(C, Tap, ["status", "--porcelain"]) =:= <<>>,
                "Installed Homebrew tap no longer matches the tested commit")
        end,
        Formula = "hegyessy/tap/zev",
        Prefix = fun() -> s(string:trim(maps:get(stdout, command(C, ["brew", "--prefix", Formula], Root, Opts)))) end,
        Installed = fun() ->
            VerifyTap(),
            case command(C, ["brew", "list", "--versions", Formula], Root, Opts#{check => false}) of
                #{status := 0} -> zev_release_evidence:installation(Prefix());
                _ -> missing
            end
        end,
        BrewOpts = Opts#{cwd => filename:dirname(Root)},
        Build = ["--build-from-source", Formula],
        Test = ["brew", "test", Formula],
        Cli = ["escript", "scripts/test_installed_cli", "--command"],
        zev_release_evidence:run(C, ReleaseRoot, homebrew, Context, [
            {"brew-install", {{Build, Opts}, Installed}, fun() ->
                #{status := Status} = command(C, ["brew", "list", "--versions", Formula], Root, Opts#{check => false}),
                Action = case Status of 0 -> "reinstall"; _ -> "install" end,
                run_check(C, Root, "brew-install", ["brew", Action | Build], BrewOpts) end},
            {"brew-test", {{Test, Opts}, Installed}, fun() ->
                run_check(C, Root, "brew-test", Test, BrewOpts) end},
            {"brew-cli", {{Cli, Opts}, Installed}, fun() ->
                run_check(C, ReleaseRoot, "brew-cli", Cli ++ [filename:join(Prefix(), "bin/zev")], Opts) end}]),
        VerifyTap()
    after git(C, Tap, ["checkout", Original]) end.
doctor(C, Root) ->
    [begin
        Info = api(C, "repos/" ++ Repo, false),
        require(maps:get(<<"default_branch">>, Info) =:= <<"main">>, Repo ++ ": expected main as the default branch"),
        api(C, "repos/" ++ Repo ++ "/pulls?state=open&per_page=1", false),
        summary(["Authenticated repository access: ", Repo])
    end || Repo <- [?REPO, ?TAP, ?REGISTRY]],
    ok = packages(C, check, Root, undefined),
    summary("The registry signing key matches the key given to new apps."),
    #{output := Output} = command(C, ["escript", filename:join(Root, "scripts/test_release_automation")], Root, #{timeout => 600000}),
    io:put_chars(Output), summary("Release automation checks passed; no release or PR was created.").

flag(true, F) -> [F]; flag(false, _) -> [].
cwd() -> {ok, D} = file:get_cwd(), D.
b(S) -> unicode:characters_to_binary(S).
s(S) -> unicode:characters_to_list(S).
summary(Message) ->
    io:format("~ts~n", [Message]),
    case os:getenv("GITHUB_STEP_SUMMARY") of false -> ok; "" -> ok; Path -> ok = file:write_file(Path, b([Message, "\n\n"]), [append]) end.
require(true, _) -> ok; require(false, Message) -> fail(Message).
fail(Message) -> error({release, b(Message)}).
