-module(zev_release_packages_tests).
-include_lib("eunit/include/eunit.hrl").

publication_test_() -> {timeout, 120, fun() -> with_release(fun(#{root := Root, remote := Remote, c := C}) ->
    ?assertEqual(2, zev_release_packages:publish(C, Root, ~"0.1.0")),
    First = head(Remote),
    Package = show(Remote, "packages/zev_web"),
    {ok, #{releases := [#{version := ~"0.1.0", dependencies := Dependencies}]}} =
        hex_registry:unpack_package(Package, ~"zev", ~"zev_web", show(Remote, "public_key")),
    ?assertEqual([{~"cowboy", ~"2.19.0"}, {~"zev", ~"~> 0.1.0"}], [{P, R} || #{package := P, requirement := R} <- Dependencies]),
    {ok, #{contents := Contents, metadata := #{~"files" := Files, ~"licenses" := [~"BSD-3-Clause"]}}} = hex_tarball:unpack(show(Remote, "tarballs/zev_web-0.1.0.tar"), memory),
    ?assertEqual([~"LICENSE", ~"rebar.config", ~"src/zev_web.app.src", ~"src/zev_web.erl"], Files),
    ?assertEqual({"LICENSE", ~"license text"}, lists:keyfind("LICENSE", 1, Contents)),
    ok = zev_release_packages:verify(C, Root),
    %% Repeating a publication changes nothing.
    ?assertEqual(2, zev_release_packages:publish(C, Root, ~"0.1.0")),
    ?assertEqual(First, head(Remote)),
    %% Changed source cannot replace a published version.
    ok = write(Root, "apps/zev/src/zev.erl", "-module(zev).\n%% changed\n"),
    ?assertError({release, _}, zev_release_packages:verify(C, Root)),
    ?assertError({release, _}, zev_release_packages:publish(C, Root, ~"0.1.0")),
    ?assertEqual(First, head(Remote)),
    app(Root, "zev", "0.1.10", "[]"), app(Root, "zev_web", "0.1.10", "[{zev, \"~> 0.1.10\"}]"),
    ?assertEqual(2, zev_release_packages:publish(C, Root, ~"0.1.10")),
    {ok, #{releases := Releases}} = hex_registry:unpack_package(show(Remote, "packages/zev"), ~"zev", ~"zev", show(Remote, "public_key")),
    ?assertEqual([~"0.1.0", ~"0.1.10"], [V || #{version := V} <- Releases])
end) end}.

refused_publication_test_() -> {timeout, 120, fun() -> with_release(fun(#{root := Root, remote := Remote, c := C}) ->
    Before = head(Remote),
    ?assertError({release, _}, zev_release_packages:publish(C, Root, ~"0.2.0")),
    app(Root, "zev_web", "0.1.0", "[{zev, {git, \"elsewhere\", {tag, \"v1\"}}}]"),
    ?assertError({release, _}, zev_release_packages:publish(C, Root, ~"0.1.0")),
    app(Root, "zev_web", "0.1.0", "[{zev_missing, \"~> 0.1.0\"}]"),
    ?assertError({release, _}, zev_release_packages:publish(C, Root, ~"0.1.0")),
    Other = filename:join(Root, "other.pem"), ok = file:write_file(Other, key()),
    true = os:putenv("ZEV_REGISTRY_KEY", Other),
    ?assertError({release, _}, zev_release_packages:check(Root)),
    ?assertEqual(Before, head(Remote))
end) end}.

with_release(Fun) -> zev_tool_files:temporary(fun(Work) ->
    Root = filename:join(Work, "framework"), Remote = filename:join(Work, "remote.git"), Seed = filename:join(Work, "seed"),
    Key = key(), KeyFile = filename:join(Work, "key.pem"), ok = file:write_file(KeyFile, Key),
    Public = zev_tool_packages:public_key(Key),
    app(Root, "zev", "0.1.0", "[]"), app(Root, "zev_web", "0.1.0", "[{zev, \"~> 0.1.0\"}, {cowboy, \"2.19.0\"}]"),
    ok = write(Root, "LICENSE", "license text"),
    ok = write(Root, "apps/zev_web/test/zev_web_tests.erl", "-module(zev_web_tests).\n"),
    ok = write(Root, "apps/zev_cli/priv/templates/registry.config.tpl",
        ["{hex, [{repos, [#{name => <<\"zev\">>, repo_url => <<\"https://registry.invalid/path\">>, repo_public_key => <<\"", Public, "\">>}]}]}.\n"]),
    git(Root, ["init", "-q", "-b", "main"]), git(Root, ["add", "apps/zev", "apps/zev_web"]),
    ok = write(Root, "apps/zev/priv/untracked", "private"),
    ok = write(Seed, "public/path/public_key", Public),
    git(Seed, ["init", "-q", "-b", "main"]), git(Seed, ["add", "."]), commit(Seed),
    git(Work, ["clone", "-q", "--bare", Seed, Remote]),
    C = #{registry_timeout => 0, registry_interval => 0,
        fetch => fun("https://registry.invalid/path/" ++ File) -> show(Remote, File) end,
        checkout => fun("hegyessy/zev-registry", "main", F) -> zev_tool_files:temporary(fun(Clone) ->
            git(Clone, ["clone", "-q", Remote, "repo"]), Repo = filename:join(Clone, "repo"),
            git(Repo, ["config", "user.name", "Test"]), git(Repo, ["config", "user.email", "test@example.invalid"]),
            git(Repo, ["config", "commit.gpgsign", "false"]), F(Repo) end) end},
    Previous = os:getenv("ZEV_REGISTRY_KEY"), true = os:putenv("ZEV_REGISTRY_KEY", KeyFile),
    try Fun(#{root => Root, remote => Remote, c => C})
    after case Previous of false -> os:unsetenv("ZEV_REGISTRY_KEY"); _ -> os:putenv("ZEV_REGISTRY_KEY", Previous) end end
end).

app(Root, Name, Version, Deps) ->
    ok = write(Root, ["apps/", Name, "/rebar.config"], ["{deps, ", Deps, "}.\n"]),
    ok = write(Root, ["apps/", Name, "/src/", Name, ".erl"], ["-module(", Name, ").\n"]),
    ok = write(Root, ["apps/", Name, "/src/", Name, ".app.src"],
        ["{application, ", Name, ", [{description, \"Fixture\"}, {vsn, \"", Version, "\"}]}.\n"]).
key() -> Key = public_key:generate_key({rsa, 2048, 65537}),
    public_key:pem_encode([public_key:pem_entry_encode('RSAPrivateKey', Key)]).
write(Root, Path, Data) -> zev_tool_files:write(filename:join(Root, lists:flatten(Path)), Data).
head(Remote) -> git(Remote, ["rev-parse", "main"]).
show(Remote, File) -> maps:get(stdout, zev_release:command(#{}, ["git", "show", "main:public/path/" ++ File], Remote, #{})).
commit(Root) -> git(Root, ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "Seed"]).
git(Root, Args) -> zev_release:git(#{}, Root, Args).
