-module(zev_containers_tests).
-include_lib("eunit/include/eunit.hrl").

experimental_options_test() ->
    ?assertEqual(#{arch => "arm64", jit_single => false, keep_images => false},
        zev_containers:options([])),
    ?assertError(experimental_jit_single_requires_amd64,
        zev_containers:options(["--experimental-jit-single"])),
    ?assertMatch(#{arch := "amd64", jit_single := true},
        zev_containers:options(["--experimental-jit-single", "--arch", "amd64"])),
    ?assertError(experimental_jit_single_requires_amd64,
        zev_containers:options(["--arch", "amd64", "--experimental-jit-single", "--arch", "arm64"])).

experimental_recipe_boundary_test() ->
    %% Exercise the actual recipe, and refuse a changed release-command anchor.
    Root = filename:absname("../../..", filename:dirname(?FILE)),
    Recipe = zev_tool_files:read(filename:join(Root, "apps/zev_cli/priv/templates/Dockerfile.tpl")),
    Changed = zev_containers:experimental_dockerfile(Recipe),
    ?assertEqual(Recipe, binary:replace(Changed,
        <<"env ERL_AFLAGS='+JMsingle true' bin/zev release">>, <<"bin/zev release">>)),
    ?assertEqual(nomatch, binary:match(Changed, <<"ENV ERL_AFLAGS">>)),
    ?assertError({badmatch, [<<"changed recipe">>]},
        zev_containers:experimental_dockerfile(<<"changed recipe">>)).

snapshot_boundary_test() ->
    zev_tool_files:temporary(fun(Work) ->
        Source = filename:join(Work, "source"), Target = filename:join(Work, "snapshot"),
        ok = file:make_dir(Source), ok = file:make_dir(Target),
        git(["init", "-q"], Source),
        Files = [{"src/app.erl", <<"current source">>}, {".env", <<"secret">>},
            {".env.example", <<"public example">>}, {"_build/default/host.beam", <<"host build">>},
            {"tools/integration/_build/host.beam", <<"nested host build">>},
            {".rebar3/cache", <<"host cache">>}, {"private.key", <<"private key">>},
            {"apps/zev_supabase/test/fixtures/private.key", <<"private key">>},
            {"config/secrets/token", <<"private token">>},
            {"_checkouts/stale/src/stale.erl", <<"host override">>},
            {"data/private", <<"private data">>}],
        Fixtures = ["apps/zev_supabase/test/fixtures/localhost.key",
            "apps/zev_supabase_web/test/fixtures/localhost.key"],
        [ok = zev_tool_files:write(filename:join(Source, Name), <<"public TLS fixture">>) || Name <- Fixtures],
        [ok = zev_tool_files:write(filename:join(Source, Name), Bytes) || {Name, Bytes} <- Files],
        %% Explicitly tracked private files must also stay outside the image.
        git(["add", "."], Source),
        ok = zev_tool_files:write(filename:join(Source, "src/app.erl"), <<"uncommitted edit">>),
        ok = zev_tool_files:write(filename:join(Source, "new.erl"), <<"new source">>),
        %% Real checkout inventories exceed the streamed diagnostic-tail limit.
        Extra = ["inventory/" ++ integer_to_list(N) ++ lists:duplicate(80, $x) ++ ".erl" || N <- lists:seq(1, 120)],
        [ok = zev_tool_files:write(filename:join(Source, Name), <<"source">>) || Name <- Extra],
        ok = zev_containers:snapshot(Source, Target),
        ?assertEqual(<<"uncommitted edit">>, zev_tool_files:read(filename:join(Target, "src/app.erl"))),
        ?assertEqual(<<"new source">>, zev_tool_files:read(filename:join(Target, "new.erl"))),
        ?assertEqual(<<"public example">>, zev_tool_files:read(filename:join(Target, ".env.example"))),
        [?assertEqual(<<"public TLS fixture">>, zev_tool_files:read(filename:join(Target, Name))) || Name <- Fixtures],
        [?assertEqual(<<"source">>, zev_tool_files:read(filename:join(Target, Name))) || Name <- Extra],
        [?assertNot(filelib:is_file(filename:join(Target, Name))) || {Name, _} <- Files,
            Name =/= "src/app.erl", Name =/= ".env.example"]
    end).

symlink_boundary_test() ->
    zev_tool_files:temporary(fun(Work) ->
        Source = filename:join(Work, "source"), Target = filename:join(Work, "snapshot"),
        ok = file:make_dir(Source), ok = file:make_dir(Target),
        git(["init", "-q"], Source),
        Link = filename:join(Source, "private-link"),
        ok = file:make_symlink("/etc/passwd", Link),
        BinaryLink = list_to_binary(Link),
        ?assertError({source_symlink_not_allowed, BinaryLink}, zev_containers:snapshot(Source, Target)),
        ok = file:delete(Link),
        ok = zev_tool_files:write(filename:join(Source, "scripts/tool"), <<"current source">>),
        ok = filelib:ensure_dir(filename:join(Source, "bin/tool")),
        ok = file:make_symlink("../scripts/tool", filename:join(Source, "bin/tool")),
        ok = zev_containers:snapshot(Source, Target),
        ?assertEqual({ok, "../scripts/tool"}, file:read_link(filename:join(Target, "bin/tool")))
    end).

git(Args, Cwd) ->
    Port = open_port({spawn_executable, os:find_executable("git")},
        [binary, exit_status, stderr_to_stdout, {args, Args}, {cd, Cwd}]),
    git_done(Port).
git_done(Port) ->
    receive
        {Port, {data, _}} -> git_done(Port);
        {Port, {exit_status, 0}} -> ok;
        {Port, {exit_status, Status}} -> error({git_failed, Status})
    after 10000 -> port_close(Port), error(git_timeout)
    end.
