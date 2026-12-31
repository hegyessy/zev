-module(zev_cli_move_tests).
-include_lib("eunit/include/eunit.hrl").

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
    Run = fun() -> zev_cli_move:run(#{root => Root, build_root => Root}, bundle(), #{}, Never) end,
    put(Root, "rebar.config", "{deps, [{zev, \"~> 0.10.0\"}]}.\n"),
    ?assertEqual(0, Run()),
    Config = iolist_to_binary(["{hex, [{repos, []}]}.\n{deps, [", git(zev, "{tag, \"v0.7.0\"}"), "]}.\n"]),
    put(Root, "rebar.config", Config),
    ?assertEqual(1, Run()),
    ?assertEqual(Config, zev_cli_files:read(filename:join(Root, "rebar.config")))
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
