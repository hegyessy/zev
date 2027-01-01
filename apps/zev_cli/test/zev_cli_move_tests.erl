-module(zev_cli_move_tests).
-include_lib("eunit/include/eunit.hrl").

linked_launcher_test() -> with_app(fun(Root) ->
    put(Root, "rebar.config", ["{deps, [", git(zev, "{tag, \"v0.7.0\"}"), "]}.\n"]),
    {ok, #{deps := Deps}} = zev_cli_deps:inspect_setup(Root, #{}),
    put(Root, "tools/tailwind", "original"),
    Bin = filename:join(Root, "bin"),
    ok = file:make_symlink("tools", Bin),
    Plan = fun() -> zev_cli_move:plan(Root, bundle(), Deps, "v0.11.0", []) end,
    ?assertThrow({cli_error, _}, Plan()),
    ok = file:delete(Bin),
    ok = file:make_dir(Bin),
    ok = file:make_symlink("../tools/tailwind", filename:join(Bin, "tailwind")),
    ?assertThrow({cli_error, _}, Plan()),
    ?assertEqual(~"original", zev_cli_files:read(filename:join(Root, "tools/tailwind")))
end).

git_app_moves_to_versions_test() -> with_app(fun(Root) ->
    put(Root, "rebar.config", ["%% Keep café.\n{deps, [", git(zev, "{tag, \"v0.7.0\"}"), ", cowboy, ",
        git(zev_passkey, "{ref, \"250cb324c57503ba3d6b454519d3d26c8529112c\"}"), "]}.\n"]),
    put(Root, "rebar.config.script", ["Tool = ", git(zev_tailwind, "\n    {tag, \"v0.7.0\"}"),
        ",\n[{deps, proplists:get_value(deps, CONFIG) ++ [Tool]} | proplists:delete(deps, CONFIG)].\n"]),
    put(Root, "bin/zev.escript", "old launcher\n"), put(Root, "bin/tailwind", "old tool\n"),
    {ok, #{deps := Deps}} = zev_cli_deps:inspect_setup(Root, #{}),
    {Original, Planned} = zev_cli_move:plan(Root, bundle(), Deps, "v0.11.0", "\n{hex, []}.\n"),
    ?assertEqual(~"old launcher\n", maps:get("bin/zev.escript", Original)),
    ?assertEqual(unicode:characters_to_binary("%% Keep café.\n{deps, [{zev, \"~> 0.11.0\"}, cowboy, "
        "{zev_passkey, \"~> 0.11.0\"}]}.\n\n{hex, []}.\n"), maps:get("rebar.config", Planned)),
    ?assertMatch(<<"Tool = {zev_tailwind, \"~> 0.11.0\"},\n", _/binary>>, maps:get("rebar.config.script", Planned)),
    ?assertEqual(zev_cli_files:read(filename:join(bundle(), "priv/bin/zev.escript")), maps:get("bin/zev.escript", Planned)),
    ?assertEqual(~"old launcher\n", zev_cli_files:read(filename:join(Root, "bin/zev.escript")))
end).

computed_dependency_is_refused_test() -> with_app(fun(Root) ->
    put(Root, "rebar.config", "{deps, []}.\n"),
    put(Root, "rebar.config.script", ["Tag = \"v0.7.0\", [{deps, [", git(zev, "{tag, Tag}"), "]}].\n"]),
    {ok, #{deps := Deps}} = zev_cli_deps:inspect_setup(Root, #{}),
    ?assertThrow({cli_error, _}, zev_cli_move:plan(Root, bundle(), Deps, "v0.11.0", []))
end).

unsupported_apps_are_unchanged_test() -> with_app(fun(Root) ->
    Never = fun(_, _, _) -> error(rebar_must_not_run) end,
    Run = fun() -> zev_cli_move:run(#{root => Root, build_root => Root}, offline_bundle(Root), #{}, Never) end,
    put(Root, "rebar.config", "{deps, [{zev, \"~> 0.10.0\"}]}.\n"),
    ?assertEqual({0, ~""}, stderr(Run)),
    Config = iolist_to_binary(["{hex, [{repos, []}]}.\n{deps, [", git(zev, "{tag, \"v0.7.0\"}"), "]}.\n"]),
    put(Root, "rebar.config", Config),
    %% The app's own files decide this refusal, so it comes before any registry
    %% lookup: a lookup would fail here and report the network instead.
    ?assertEqual({1, iolist_to_binary(["zev registry: rebar.config already has a hex entry. "
        "Add this repository to its repos list, then retry:\n", offline_entry(), "\n"])}, stderr(Run)),
    ?assertEqual(Config, zev_cli_files:read(filename:join(Root, "rebar.config")))
end).

%% A launcher in a shared folder must not be replaced through the app's link to it.
linked_launchers_are_refused_test() -> with_app(fun(Parent) ->
    App = filename:join(Parent, "app"), Shared = filename:join(Parent, "shared"),
    Config = iolist_to_binary(["{deps, [", git(zev, "{tag, \"v0.7.0\"}"), "]}.\n"]),
    put(App, ".zev", "test_app\n"), put(App, "rebar.config", Config),
    put(App, "bin/zev.escript", "old launcher\n"), put(Shared, "tailwind", "shared tool\n"),
    ok = file:make_symlink(filename:join(Shared, "tailwind"), filename:join(App, "bin/tailwind")),
    Never = fun(_, _, _) -> error(rebar_must_not_run) end,
    %% Like the hex refusal, this one is decided by the app's own files: the
    %% closed registry is never asked, so the link is what gets reported.
    ?assertEqual({1, ~"""
        zev registry: bin/tailwind is a symbolic link. zev registry replaces the app's launchers and does not write through links. Replace the link with a copy of its target, then retry.

        """},
        stderr(fun() -> zev_cli_move:run(#{root => App, build_root => App}, offline_bundle(Parent), #{}, Never) end)),
    {ok, #{deps := Deps}} = zev_cli_deps:inspect_setup(App, #{}),
    Plan = fun() -> zev_cli_move:plan(App, bundle(), Deps, "v0.11.0", []) end,
    ?assertThrow({cli_error, "bin/tailwind is a symbolic link." ++ _}, Plan()),
    %% A linked bin folder leads outside the app for every launcher in it.
    ok = file:del_dir_r(filename:join(App, "bin")), put(Shared, "zev.escript", "shared launcher\n"),
    ok = file:make_symlink(Shared, filename:join(App, "bin")),
    ?assertThrow({cli_error, "bin is a symbolic link." ++ _}, Plan()),
    ?assertEqual({~"shared tool\n", ~"shared launcher\n", Config}, {zev_cli_files:read(filename:join(Shared, "tailwind")),
        zev_cli_files:read(filename:join(Shared, "zev.escript")), zev_cli_files:read(filename:join(App, "rebar.config"))})
end).

git(Name, Revision) ->
    ["{", atom_to_list(Name), ", {git_subdir, \"mirror\", ", Revision, ", \"apps/", atom_to_list(Name), "\"}}"].
bundle() -> code:lib_dir(zev_cli).
put(Root, Path, Data) ->
    File = filename:join(Root, Path), ok = filelib:ensure_dir(File),
    ok = file:write_file(File, unicode:characters_to_binary(Data)).
with_app(Fun) ->
    Root = filename:join("/tmp", "zev-move-test-" ++ integer_to_list(erlang:unique_integer([positive]))),
    put(Root, ".zev", "test_app\n"),
    try Fun(Root) after ok = file:del_dir_r(Root) end.

%% A CLI bundle whose registry is a closed loopback port: nothing can answer,
%% and no test reaches the published registry.
offline_bundle(Root) ->
    put(Root, "cli/priv/templates/registry.config.tpl", offline_entry()),
    filename:join(Root, "cli").
offline_entry() ->
    ~"""
    {hex, [{repos, [#{name => <<"zev">>, repo_url => <<"http://127.0.0.1:1/none">>,
        repo_public_key => <<"not a key">>}]}]}.

    """.

%% Stand in for the standard error device to read what a command reported.
stderr(Fun) ->
    Device = whereis(standard_error), Test = self(),
    Reader = spawn_link(fun Loop() -> receive {io_request, From, Ref, Request} ->
        Test ! {stderr, case Request of
            {put_chars, unicode, M, F, A} -> apply(M, F, A);
            {put_chars, unicode, Chars} -> Chars
        end},
        From ! {io_reply, Ref, ok}, Loop()
    end end),
    true = unregister(standard_error), true = register(standard_error, Reader),
    Result = try Fun() after
        true = unregister(standard_error), true = register(standard_error, Device),
        unlink(Reader), exit(Reader, kill)
    end,
    {Result, unicode:characters_to_binary(written())}.
written() -> receive {stderr, Chars} -> [Chars | written()] after 0 -> [] end.
