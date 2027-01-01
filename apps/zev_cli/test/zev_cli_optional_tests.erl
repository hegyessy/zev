-module(zev_cli_optional_tests).
-include_lib("eunit/include/eunit.hrl").

reject_trailing_newline_test() ->
    ?assertThrow({cli_error, _}, zev_cli_scaffold:app_name("demo_space\n")),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page_name("posts/show\n")),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:route_path("/posts/show\n")).

spaced_map_test() ->
    [with_project(fun(Root) ->
        Path = "src/cli_example.erl",
        Before = read(Root, Path),
        Source = binary:replace(Before, ~"#{", Opener, [global]),
        ?assertNotEqual(Before, Source),
        ok = write(Root, Path, Source),
        ok = zev_cli_files:apply(Root, plan(Root, [sessions]), existing, false),
        ?assertMatch(#{views := #{layout := ~"layouts/site"},
                       sessions := #{store := memory}}, app_config(Root)),
        ?assertNotEqual(nomatch, binary:match(read(Root, Path), Opener)),
        ?assertEqual([], plan(Root, [sessions]))
    end) || Opener <- [~"# {", ~"# % café {\n  {"]].

optional_commands_test() ->
    [?assertEqual({add_optional, Feature, #{dry_run => true}},
        zev_cli:parse(["add", atom_to_list(Feature), "--dry-run"])) ||
        Feature <- [sessions, data, html, live, export]],
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <- [
        ["add", "sessions", "--dry-run", "--dry-run"],
        ["add", "data", "--force"], ["add", "html", "--preflight"],
        ["add", "export", "--force"]]].

export_setup_adds_only_matching_static_package_test() -> with_project(fun(Root) ->
    Before = snapshot(Root),
    Plan = plan(Root, [export]),
    ?assertEqual(["rebar.config", "src/cli_example.app.src"],
        lists:sort([element(2, Op) || Op <- Plan])),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    OriginalDeps = proplists:get_value(deps, consult(Root, "rebar.config")),
    [{application, cli_example, OriginalProps}] = consult(Root, "src/cli_example.app.src"),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Deps = proplists:get_value(deps, consult(Root, "rebar.config")),
    {zev, Version} = lists:keyfind(zev, 1, OriginalDeps),
    ?assertEqual([{zev_static, Version}],
        Deps -- OriginalDeps),
    [{application, cli_example, Props}] = consult(Root, "src/cli_example.app.src"),
    ?assertEqual([zev_static], proplists:get_value(applications, Props) --
        proplists:get_value(applications, OriginalProps)),
    ?assertEqual(proplists:get_value("src/cli_example.erl", Before),
        proplists:get_value("src/cli_example.erl", snapshot(Root))),
    ?assertEqual([], plan(Root, [export]))
end).

manual_setup_flags_test() ->
    ?assertEqual({generate, "live", "greeting", #{manual_setup => true}},
        zev_cli:parse(["g", "live", "greeting", "--manual-setup"])),
    ?assertEqual({generate, "resource", "member", #{fields => ["name:text"],
        path => "/members", manual_setup => true, no_route => true, manual_database => true}},
        zev_cli:parse(["g", "resource", "member", "name:text", "--path", "/members",
            "--manual-setup", "--no-route", "--manual-database"])),
    ?assertEqual({generate, "model", "member", #{fields => ["name:text"], manual_setup => true}},
        zev_cli:parse(["g", "model", "member", "name:text", "--manual-setup"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <- [
        ["g", "page", "member", "--manual-setup"],
        ["g", "route", "member", "--path", "/members", "--manual-setup"],
        ["g", "template", "member", "--manual-setup"],
        ["add", "sessions", "--manual-setup"],
        ["g", "resource", "member", "name:text", "--manual-setup", "--manual-setup"]]].

model_setup_adds_only_store_dependency_test() -> with_project(fun(Root) ->
    Before = snapshot(Root),
    Opts = #{fields => ["name:text"]},
    {Plan, Instructions} = zev_cli_generate:plan("model", bundle(), Root, "cli_example", "member", Opts),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"zev_store")),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Deps = proplists:get_value(deps, consult(Root, "rebar.config")),
    {zev, Version} = lists:keyfind(zev, 1, Deps),
    ?assertEqual({zev_store, Version},
        lists:keyfind(zev_store, 1, Deps)),
    ?assertNot(lists:keymember(zev_sqlite, 1, Deps)),
    [{application, cli_example, Properties}] = consult(Root, "src/cli_example.app.src"),
    ?assert(lists:member(zev_store, proplists:get_value(applications, Properties))),
    ?assertNot(filelib:is_file(filename:join(Root, "config/sys.config"))),
    ?assertEqual([], plan(Root, [model])),
    ?assertEqual(proplists:get_value("src/cli_example.erl", Before),
        proplists:get_value("src/cli_example.erl", snapshot(Root)))
end).

model_manual_setup_preserves_custom_manifest_test() -> with_project(fun(Root) ->
    Path = "src/cli_example.app.src.script",
    ok = write(Root, Path, ~"CONFIG.\n"),
    Before = snapshot(Root),
    Opts = #{fields => ["name:text"]},
    try zev_cli_generate:plan("model", bundle(), Root, "cli_example", "member", Opts) of
        _ -> error(expected_manual_setup)
    catch throw:{cli_error, Message} ->
        ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Message), ~"--manual-setup"))
    end,
    ?assertEqual(Before, snapshot(Root)),
    {Plan, Instructions} = zev_cli_generate:plan("model", bundle(), Root, "cli_example", "member",
        Opts#{manual_setup => true}),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"Add zev_store")),
    ?assertEqual([], [Op || Op <- Plan, lists:member(element(2, Op), ["rebar.config", "src/cli_example.app.src", Path])]),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root))
end).

optional_setup_preview_and_idempotence_test() -> with_project(fun(Root) ->
    Before = snapshot(Root),
    Plan = plan(Root, [sessions, data, html]),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Config = consult(Root, "rebar.config"),
    Deps = proplists:get_value(deps, Config),
    [begin
        {Name, Source} = lists:keyfind(Name, 1, Deps),
        ?assertMatch("~> " ++ _, Source)
    end || Name <- [zev_session, zev_csrf, zev_store, zev_sqlite, zev_html]],
    [{application, cli_example, Properties}] = consult(Root, "src/cli_example.app.src"),
    [?assert(lists:member(Name, proplists:get_value(applications, Properties))) ||
        Name <- [zev_session, zev_csrf, zev_store, zev_sqlite, zev_html]],
    ?assertNot(filelib:is_file(filename:join(Root, "config/sys.config"))),
    ?assertNot(filelib:is_file(filename:join(Root, "config/release.config.example"))),
    ?assertEqual(undefined, proplists:get_value(config, proplists:get_value(shell, Config))),
    ?assertEqual(undefined, proplists:get_value(sys_config, proplists:get_value(relx, Config))),
    ?assertNotEqual(nomatch, binary:match(read(Root, ".gitignore"), ~"/data/")),
    ?assertMatch(#{views := #{layout := ~"layouts/site"},
        sessions := #{store := memory, origin := development}}, app_config(Root)),
    ?assertEqual(#{store => memory, origin => development},
        maps:get(sessions, app_config(Root))),
    ?assertNot(filelib:is_dir(filename:join(Root, "data"))),
    ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_db.erl"))),
    ?assertEqual([], plan(Root, [sessions, data, html]))
end).

data_setup_keeps_shell_and_release_configuration_separate_test() -> with_project(fun(Root) ->
    Config = binary:replace(read(Root, "rebar.config"),
        ~"{shell, [{apps, [cli_example]}]}",
        ~"{shell, [{apps, [cli_example]}, {config, \"config/development.config\"}, {start_clean, true}]}"),
    ok = write(Root, "rebar.config", <<"%% Keep release and shell options.\n", Config/binary>>),
    OriginalRelx = proplists:get_value(relx, consult(Root, "rebar.config")),
    Sys = ~"%% Keep application settings.\n[{kernel, [{logger_level, warning}]}].\n",
    ok = write(Root, "config/development.config", Sys),
    Before = snapshot(Root),
    Plan = plan(Root, [data]),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Sys, read(Root, "config/development.config")),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    New = consult(Root, "rebar.config"),
    ?assertEqual("config/development.config", proplists:get_value(config, proplists:get_value(shell, New))),
    Relx = proplists:get_value(relx, New),
    ?assertEqual(OriginalRelx, Relx),
    ?assertEqual(Sys, read(Root, "config/development.config")),
    ?assertNot(filelib:is_file(filename:join(Root, "config/sys.config"))),
    ?assertEqual([], plan(Root, [data]))
end).

data_setup_preserves_explicit_release_config_test() ->
    [with_project(fun(Root) ->
        Config = binary:replace(read(Root, "rebar.config"), ~"{relx, [", iolist_to_binary([~"{relx, [", Entry, ~", "])),
        ok = write(Root, "rebar.config", Config),
        Original = proplists:get_value(relx, consult(Root, "rebar.config")),
        ok = zev_cli_files:apply(Root, plan(Root, [data]), existing, false),
        ?assertEqual(Original, proplists:get_value(relx, consult(Root, "rebar.config"))),
        ?assertEqual([], plan(Root, [data]))
    end) || Entry <- [~"{sys_config, \"config/production.config\"}", ~"{sys_config, false}",
        ~"{sys_config_src, \"config/production.config.src\"}", ~"{sys_config_src, false}"]].

data_setup_preserves_profile_release_config_test() ->
    [with_project(fun(Root) ->
        Config = binary:replace(read(Root, "rebar.config"),
            ~"{profiles, [{prod, [{erl_opts, [no_debug_info]}]}]}",
            iolist_to_binary([~"{profiles, [{prod, [{erl_opts, [no_debug_info]}, {relx, [", Entry, ~"]}]}]}"])),
        ok = write(Root, "rebar.config", Config),
        Before = consult(Root, "rebar.config"),
        ok = zev_cli_files:apply(Root, plan(Root, [data]), existing, false),
        After = consult(Root, "rebar.config"),
        ?assertEqual(proplists:get_value(profiles, Before), proplists:get_value(profiles, After)),
        ?assertEqual(proplists:get_value(relx, Before), proplists:get_value(relx, After)),
        ?assertEqual([], plan(Root, [data]))
    end) || Entry <- [~"{sys_config, \"config/prod.config\"}", ~"{sys_config, false}",
        ~"{sys_config_src, \"config/prod.config.src\"}", ~"{sys_config_src, false}"]].

data_setup_preserves_implicit_release_config_test() ->
    [with_project(fun(Root) ->
        Config = binary:replace(read(Root, "rebar.config"),
            ~"{shell, [{apps, [cli_example]}]}",
            ~"{shell, [{apps, [cli_example]}, {config, \"config/development.config\"}]}"),
        ok = write(Root, "rebar.config", Config),
        Release = ~"%% Keep the implicit release choice.\n[{mnesia, [{dir, \"/srv/custom/store\"}]}].\n",
        ok = write(Root, Path, Release),
        Original = proplists:get_value(relx, consult(Root, "rebar.config")),
        ok = zev_cli_files:apply(Root, plan(Root, [data]), existing, false),
        ?assertEqual(Original, proplists:get_value(relx, consult(Root, "rebar.config"))),
        ?assertEqual(Release, read(Root, Path)),
        ?assertEqual([], plan(Root, [data]))
    end) || Path <- ["config/sys.config", "config/sys.config.src"]].

data_setup_preserves_default_release_source_precedence_test() -> with_project(fun(Root) ->
    Src = ~"[{mnesia, [{dir, \"${MNESIA_DIR}\"}]}].\n",
    ok = write(Root, "config/sys.config.src", Src),
    Original = proplists:get_value(relx, consult(Root, "rebar.config")),
    ok = zev_cli_files:apply(Root, plan(Root, [data]), existing, false),
    ?assertEqual(Original, proplists:get_value(relx, consult(Root, "rebar.config"))),
    ?assertEqual(Src, read(Root, "config/sys.config.src")),
    ?assertNot(filelib:is_file(filename:join(Root, "config/sys.config"))),
    ?assertEqual([], plan(Root, [data]))
end).

data_setup_preserves_release_choice_for_nonplain_shell_config_test() ->
    [with_project(fun(Root) ->
        Config = binary:replace(read(Root, "rebar.config"),
            ~"{shell, [{apps, [cli_example]}]}",
            iolist_to_binary(["{shell, [{apps, [cli_example]}, {config, ",
                io_lib:format("~tp", [Path]), "}]}"])),
        ok = write(Root, "rebar.config", Config),
        OriginalRelx = proplists:get_value(relx, consult(Root, "rebar.config")),
        ok = write(Root, Path, [
            "%% Keep application-owned config composition.\n[", Entry,
            ", {kernel, [{logger_level, warning}]}].\n"]),
        [OriginalSettings] = consult(Root, Path),
        Before = snapshot(Root),
        Plan = plan(Root, [data]),
        ?assertEqual(Before, snapshot(Root)),
        ok = zev_cli_files:apply(Root, Plan, existing, true),
        ?assertEqual(Before, snapshot(Root)),
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        ?assertEqual(OriginalRelx, proplists:get_value(relx, consult(Root, "rebar.config"))),
        [Settings] = consult(Root, Path),
        ?assertEqual(OriginalSettings, Settings),
        ?assertNotEqual(nomatch, binary:match(read(Root, Path), Entry)),
        ?assertNot(filelib:is_file(filename:join(Root, "config/included.config"))),
        ?assertEqual([], plan(Root, [data]))
    end) || {Path, Entry} <- [{"config/development.config", ~"\"included.config\""},
        {"config/development.config", ~"custom_entry"},
        {"config/development.config", ~"{custom, disabled}"},
        {"config/sys.config", ~"\"included.config\""}]].

data_setup_preserves_separate_relx_config_test() ->
    [with_project(fun(Root) ->
        Original = read(Root, "rebar.config"),
        [Prefix, ReleaseTail] = binary:split(Original, ~"{relx, ["),
        [_Release, Suffix] = binary:split(ReleaseTail, ~"]}.\n{profiles"),
        Config = iolist_to_binary([Prefix, Base, "{profiles", Suffix]),
        ok = write(Root, "rebar.config", Config),
        OriginalRelx = proplists:get_value(relx, consult(Root, "rebar.config")),
        Relx = ~"%% Keep the separate release configuration.\n{release, {cli_example, \"0.1.0\"}, [sasl, cli_example]}.\n{sys_config, \"config/production.config\"}.\n",
        ok = write(Root, "relx.config", Relx),
        Before = snapshot(Root),
        Plan = plan(Root, [data]),
        ?assertEqual(Before, snapshot(Root)),
        ok = zev_cli_files:apply(Root, Plan, existing, true),
        ?assertEqual(Before, snapshot(Root)),
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        ?assertEqual(Relx, read(Root, "relx.config")),
        ?assertEqual(OriginalRelx,
            proplists:get_value(relx, consult(Root, "rebar.config"))),
        ?assertEqual([], plan(Root, [data]))
    end) || Base <- [<<>>, ~"{relx, []}.\n"]].

data_setup_keeps_existing_deployment_example_test() -> with_project(fun(Root) ->
    Example = ~"%% Application-owned deployment notes.\n[{mnesia, [{dir, \"/srv/chosen/store\"}]}].\n",
    ok = write(Root, "config/release.config.example", Example),
    ok = zev_cli_files:apply(Root, plan(Root, [data]), existing, false),
    ?assertEqual(Example, read(Root, "config/release.config.example")),
    ?assertEqual([], plan(Root, [data]))
end).

data_setup_gitignore_conflict_is_atomic_test() -> with_project(fun(Root) ->
    Plan = plan(Root, [data]),
    ok = write(Root, ".gitignore", ~"/custom/\n"),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(Before, snapshot(Root))
end).

data_setup_preserves_scripted_release_options_test() -> with_project(fun(Root) ->
    Script = ~B'[{relx, [{sys_config, "config/deploy.config"}]} | proplists:delete(relx, CONFIG)].',
    ok = write(Root, "rebar.config.script", Script),
    ok = zev_cli_files:apply(Root, plan(Root, [data]), existing, false),
    {ok, Effective} = zev_cli_deps:read_config(Root),
    ?assertEqual([{sys_config, "config/deploy.config"}], proplists:get_value(relx, Effective)),
    ?assertEqual(Script, read(Root, "rebar.config.script")),
    ?assertEqual([], plan(Root, [data]))
end).

optional_features_are_independent_test() -> with_project(fun(Root) ->
    Original = read(Root, "src/cli_example.erl"),
    ok = zev_cli_files:apply(Root, plan(Root, [html]), existing, false),
    ?assertEqual(Original, read(Root, "src/cli_example.erl")),
    ?assertNot(filelib:is_file(filename:join(Root, "config/sys.config"))),
    ?assertEqual(false, lists:keymember(zev_session, 1,
        proplists:get_value(deps, consult(Root, "rebar.config")))),
    ok = zev_cli_files:apply(Root, plan(Root, [data]), existing, false),
    ?assertEqual(Original, read(Root, "src/cli_example.erl")),
    ?assertNot(maps:is_key(sessions, app_config(Root))),
    ?assertEqual(false, lists:keymember(zev_session, 1,
        proplists:get_value(deps, consult(Root, "rebar.config"))))
end).

optional_setup_uses_project_pin_test() -> with_git_project(fun(Root) ->
    {zev, {git_subdir, _, {tag, OldTag}, _}} = lists:keyfind(zev, 1,
        proplists:get_value(deps, consult(Root, "rebar.config"))),
    Rebar = binary:replace(read(Root, "rebar.config"), list_to_binary(OldTag), ~"v9.8.7", [global]),
    Custom = binary:replace(Rebar, ~"git@github.com:hegyessy/zev.git",
        ~"https://example.test/our-zev.git", [global]),
    ok = write(Root, "rebar.config", <<"%% Keep project dependencies.\n", Custom/binary>>),
    ok = zev_cli_files:apply(Root, plan(Root, [sessions, data, html]), existing, false),
    Deps = proplists:get_value(deps, consult(Root, "rebar.config")),
    [begin
        ?assertEqual({Name, {git_subdir, "https://example.test/our-zev.git",
            {tag, "v9.8.7"}, "apps/" ++ atom_to_list(Name)}}, lists:keyfind(Name, 1, Deps))
    end || Name <- [zev_session, zev_csrf, zev_store, zev_sqlite, zev_html]],
    ?assertNotEqual(nomatch, binary:match(read(Root, "rebar.config"), ~"%% Keep project dependencies."))
end).

optional_setup_full_ref_test() -> with_git_project(fun(Root) ->
    Ref = "0123456789abcdef0123456789abcdef01234567",
    Original = read(Root, "rebar.config"),
    {zev, {git_subdir, Url, {tag, Tag}, _}} = lists:keyfind(zev, 1,
        proplists:get_value(deps, consult(Root, "rebar.config"))),
    Old = iolist_to_binary(io_lib:format("{tag, ~tp}", [Tag])),
    New = iolist_to_binary(io_lib:format("{ref, ~tp}", [Ref])),
    ok = write(Root, "rebar.config", binary:replace(Original, Old, New, [global])),
    ?assertMatch({error, _}, zev_cli_deps:inspect(Root)),
    ?assertMatch({error, _}, zev_cli_deps:inspect(Root, #{})),
    %% Adding the renderer to a built app leaves an older transitive lock in place.
    Lock = ~"{\"1.2.0\", []}.\n",
    ok = write(Root, "rebar.lock", Lock),
    {_, Instructions} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting", #{}),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions),
        ~"rebar3 upgrade zev_mustache,zev_view")),
    Before = snapshot(Root),
    Plan = plan(Root, [live, data]),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Deps = proplists:get_value(deps, consult(Root, "rebar.config")),
    [?assertEqual({Name, {git_subdir, Url, {ref, Ref}, "apps/" ++ atom_to_list(Name)}},
        lists:keyfind(Name, 1, Deps)) || Name <- [zev_live, zev_html, zev_mustache,
            zev_view, zev_session, zev_csrf, zev_store, zev_sqlite]],
    ?assertEqual(Lock, read(Root, "rebar.lock")),
    ?assertEqual([], plan(Root, [live, data]))
end).

optional_setup_refusal_for_invalid_or_mixed_refs_test() -> with_git_project(fun(Root) ->
    Original = read(Root, "rebar.config"),
    {zev, {git_subdir, _, {tag, Tag}, _}} = lists:keyfind(zev, 1,
        proplists:get_value(deps, consult(Root, "rebar.config"))),
    Old = iolist_to_binary(io_lib:format("{tag, ~tp}", [Tag])),
    Full = ~"{ref, \"0123456789abcdef0123456789abcdef01234567\"}",
    Cases = [binary:replace(Original, Old, Full),
        binary:replace(Original, Old, ~"{ref, \"0123456\"}", [global]),
        binary:replace(Original, Old, ~"{ref, \"0123456789abcdef0123456789abcdef0123456z\"}", [global]),
        binary:replace(Original, Old, ~"{branch, \"main\"}", [global]),
        binary:replace(binary:replace(Original, Old, Full, [global]), Full,
            ~"{ref, \"1123456789abcdef0123456789abcdef01234567\"}")],
    [begin
        ok = write(Root, "rebar.config", Config),
        Before = snapshot(Root),
        ?assertThrow({cli_error, _}, plan(Root, [live])),
        ?assertEqual(Before, snapshot(Root))
    end || Config <- Cases]
end).

optional_setup_preserves_custom_settings_test() -> with_project(fun(Root) ->
    Source = binary:replace(read(Root, "src/cli_example.erl"),
        ~"#{ip => Ip, views => #{layout => ~\"layouts/site\"}}",
        ~"#{ip => Ip, static => #{prefix => ~\"/custom\"}, views => #{layout => ~\"layouts/site\"}, sessions => #{store => memory, origin => ~\"https://custom.test\", namespace => ~\"chosen\"}}"),
    ok = write(Root, "src/cli_example.erl", Source),
    ok = write(Root, "config/sys.config",
        ~"%% Existing database location.\n[{mnesia, [{dir, \"/srv/app/data\"}]}, {kernel, [{logger_level, warning}]}].\n"),
    Rebar = binary:replace(read(Root, "rebar.config"),
        ~"{shell, [{apps, [cli_example]}]}",
        ~"{shell, [{apps, [cli_example]}, {config, \"config/sys.config\"}, {start_clean, true}]}"),
    ok = write(Root, "rebar.config", Rebar),
    OldSys = read(Root, "config/sys.config"),
    ok = zev_cli_files:apply(Root, plan(Root, [sessions, data]), existing, false),
    ?assertEqual(Source, read(Root, "src/cli_example.erl")),
    ?assertEqual(OldSys, read(Root, "config/sys.config")),
    ?assertEqual(true, proplists:get_value(start_clean,
        proplists:get_value(shell, consult(Root, "rebar.config")))),
    ?assertMatch(#{static := #{prefix := ~"/custom"},
        sessions := #{origin := ~"https://custom.test", namespace := ~"chosen"}}, app_config(Root)),
    ?assertEqual([], plan(Root, [sessions, data]))
end).

%% Erlang accepts white space and comments between # and {. New settings go
%% inside the braces wherever they are, and the module still compiles.
spaced_map_braces_test() -> with_project(fun(Root) ->
    Generated = read(Root, "src/cli_example.erl"),
    Source = binary:replace(Generated, ~"#{ip => Ip, views => #{layout => ~\"layouts/site\"}}",
        ~"# {ip => Ip, static => #\n        %% Static files.\n        {}, views => #{layout => ~\"layouts/site\"}}"),
    ?assertNotEqual(Generated, Source),
    ok = write(Root, "src/cli_example.erl", Source),
    ok = zev_cli_files:apply(Root, plan(Root, [sessions]), existing, false),
    ?assertMatch(#{sessions := #{store := memory, origin := development}}, app_config(Root)),
    ok = zev_cli_files:apply(Root, plan(Root, [live]), existing, false),
    ?assertMatch(#{static := #{include := [_]}}, app_config(Root)),
    Collection = zev_cli_optional:collection(Root, "cli_example", posts, #{path => ~"/journal/:slug"}, []),
    ok = zev_cli_files:apply(Root, Collection, existing, false),
    ?assertMatch(#{content := #{posts := #{path := ~"/journal/:slug"}}, static := #{include := [_]},
        sessions := #{store := memory}, views := #{layout := ~"layouts/site"}}, app_config(Root)),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example.erl"), ~"%% Static files.\n"))
end).

optional_setup_preserves_module_layout_test() -> with_project(fun(Root) ->
    Source = binary:replace(read(Root, "src/cli_example.erl"),
        ~"layout => ~\"layouts/site\"", ~"layout => cli_example_layout"),
    Layout = ~"-module(cli_example_layout).\n-export([render/1]).\nrender(Ctx) -> zev_view:template(Ctx, ~\"layouts/site\").\n",
    ok = write(Root, "src/cli_example.erl", Source),
    ok = write(Root, "src/cli_example_layout.erl", Layout),
    ok = zev_cli_files:apply(Root, plan(Root, [sessions, data, html]), existing, false),
    ?assertMatch(#{views := #{layout := cli_example_layout},
        sessions := #{store := memory, origin := development}}, app_config(Root)),
    ?assertEqual(Layout, read(Root, "src/cli_example_layout.erl"))
end).

optional_setup_conflicts_leave_project_unchanged_test() -> with_project(fun(Root) ->
    Plan = plan(Root, [sessions, data]),
    ok = write(Root, "src/cli_example.app.src", ~"application edited after planning"),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(Before, snapshot(Root)),
    ?assertNot(filelib:is_dir(filename:join(Root, "data")))
end).

optional_setup_rejects_computed_config_test() -> with_project(fun(Root) ->
    Source = ~"-module(cli_example).\n-export([config/0]).\nconfig() -> application:get_env(cli_example, config, #{}).\n",
    ok = write(Root, "src/cli_example.erl", Source),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, plan(Root, [sessions])),
    ?assertEqual(Before, snapshot(Root))
end).

optional_setup_preserves_imported_config_test() -> with_project(fun(Root) ->
    Source = ~"-module(cli_example).\n-import(other, [config/0]).\n-export([current_config/0]).\ncurrent_config() -> config().\n",
    ok = write(Root, "src/cli_example.erl", Source),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, plan(Root, [sessions])),
    ?assertEqual(Before, snapshot(Root))
end).

optional_setup_refuses_scripted_application_manifest_test() -> with_project(fun(Root) ->
    %% An app source script can discard all edits to the applications list by
    %% returning a fixed manifest, even when its rebar dependencies stay intact.
    Script = iolist_to_binary(io_lib:format("~tp.~n", [consult(Root, "src/cli_example.app.src")])),
    ok = write(Root, "src/cli_example.app.src.script", Script),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, plan(Root, [sessions, data, html])),
    ?assertEqual(Before, snapshot(Root))
end).

optional_setup_rejects_shared_build_root_test() -> with_project(fun(Root) ->
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, zev_cli_optional:plan(
        #{root => Root, build_root => filename:dirname(Root), app => "cli_example"}, [data], [])),
    ?assertEqual(Before, snapshot(Root))
end).

optional_setup_uses_registry_versions_test() -> with_project(fun(Root) ->
    ok = file:write_file(filename:join(Root, "rebar.config"), ~"{deps, [{zev, \"~> 0.10.0\"}]}.\n"),
    {Plan, _} = zev_cli_optional:plan(#{root => Root, build_root => Root, app => "cli_example"}, [export], []),
    {replace, _, _, Config} = lists:keyfind("rebar.config", 2, Plan),
    ?assertEqual(~"{deps, [{zev_static,\"~> 0.10.0\"}, {zev, \"~> 0.10.0\"}]}.\n", iolist_to_binary(Config))
end).

optional_setup_rejects_mismatched_pins_test() -> with_project(fun(Root) ->
    {zev, "~> " ++ Version} = lists:keyfind(zev, 1,
        proplists:get_value(deps, consult(Root, "rebar.config"))),
    %% Change just one package: installing must never repin the others.
    Config = binary:replace(read(Root, "rebar.config"), list_to_binary(Version), ~"9.8.7"),
    ok = write(Root, "rebar.config", Config),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, plan(Root, [sessions])),
    ?assertEqual(Before, snapshot(Root))
end).

optional_setup_rejects_script_overriding_new_dependency_test() -> with_project(fun(Root) ->
    %% The script preserves the original dependencies but would discard the
    %% session package added by this command. Detect that before any write.
    ok = write(Root, "rebar.config.script", ~"Deps = proplists:get_value(deps, CONFIG, []), [{deps, lists:keydelete(zev_session, 1, Deps)} | proplists:delete(deps, CONFIG)].\n"),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, plan(Root, [sessions, data])),
    ?assertEqual(Before, snapshot(Root))
end).

optional_setup_preserves_unrelated_script_dependencies_test() -> with_project(fun(Root) ->
    Script = ~"Deps = proplists:get_value(deps, CONFIG, []), [{deps, Deps ++ [{custom_json, \"1.2.3\"}]} | proplists:delete(deps, CONFIG)].\n",
    ok = write(Root, "rebar.config.script", Script),
    ok = zev_cli_files:apply(Root, plan(Root, [sessions, data]), existing, false),
    ?assertEqual(Script, read(Root, "rebar.config.script")),
    {ok, Effective} = zev_cli_deps:read_config(Root),
    Deps = proplists:get_value(deps, Effective),
    ?assertEqual({custom_json, "1.2.3"}, lists:keyfind(custom_json, 1, Deps)),
    ?assert(lists:keymember(zev_session, 1, Deps)),
    ?assertEqual([], plan(Root, [sessions, data]))
end).

optional_setup_preserves_crlf_and_unicode_test() -> with_project(fun(Root) ->
    Source = ~"%% Árvíztűrő application.\r\n-module(cli_example).\r\n-export([config/0]).\r\nconfig() -> Title = ~\"Árvíz\", #{title => Title}.\r\n",
    ok = write(Root, "src/cli_example.erl", Source),
    ok = zev_cli_files:apply(Root, plan(Root, [sessions]), existing, false),
    Updated = read(Root, "src/cli_example.erl"),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"%% Árvíztűrő application.\r\n")),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"Title = ~\"Árvíz\", #{")),
    ?assertEqual(4, length(binary:matches(Updated, ~"\r\n"))),
    ?assertEqual(4, length(binary:matches(Updated, ~"\n"))),
    ?assertMatch(#{title := ~"Árvíz", sessions := #{store := memory, origin := development}}, app_config(Root)),
    ?assertEqual([], plan(Root, [sessions]))
end).

resource_composes_setup_with_routes_and_database_test() -> with_project(fun(Root) ->
    Original = read(Root, "src/cli_example.erl"),
    Options = #{fields => ["name:text"], path => "/members"},
    {Plan, Instructions} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "member", Options),
    Next = iolist_to_binary(Instructions),
    {Build, _} = binary:match(Next, ~"Next: bin/zev build"),
    {Setup, _} = binary:match(Next, ~"bin/zev db setup --offline"),
    {Serve, _} = binary:match(Next, ~"Then: bin/zev server"),
    ?assert(Build < Setup andalso Setup < Serve),
    ?assertEqual(1, length([Op || Op = {replace, "src/cli_example.erl", _, _} <- Plan])),
    Before = snapshot(Root),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    App = read(Root, "src/cli_example.erl"),
    ?assertNotEqual(Original, App),
    ?assertNotEqual(nomatch, binary:match(App, ~"cli_example_member_page")),
    ?assertNotEqual(nomatch, binary:match(App, ~"{zev_store, cli_example_db:options()}")),
    ?assertNotEqual(nomatch, binary:match(App, ~"zev_pool:child_spec(cli_example_db, cli_example_db:options())")),
    ?assertMatch(#{views := #{layout := ~"layouts/site"},
        sessions := #{store := memory, origin := development}}, app_config(Root)),
    ?assertEqual([], plan(Root, [sessions, data])),
    ?assertNot(filelib:is_dir(filename:join(Root, "data")))
end).

additional_resource_extends_models_and_reuses_pool_test() -> with_project(fun(Root) ->
    Add = fun(Name, Path) ->
        {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", Name,
            #{fields => ["name:text"], path => Path}),
        zev_cli_files:apply(Root, Plan, existing, false)
    end,
    ok = Add("member", "/members"),
    Database = "src/cli_example_db.erl",
    %% Keep hand-written code and comments around the model list.
    Db = binary:replace(read(Root, Database), ~"[cli_example_member]",
        ~"[\n        %% Existing model\n        cli_example_member\n    ]"),
    ok = write(Root, Database, Db),
    ok = Add("book", "/books"),
    App = read(Root, "src/cli_example.erl"),
    ?assertEqual(1, length(binary:matches(App, ~"zev_pool:child_spec("))),
    ?assertEqual(1, length(binary:matches(App, ~"database() ->"))),
    ?assertNotEqual(nomatch, binary:match(read(Root, Database), ~"%% Existing model")),
    {ok, cli_example_db, Beam} = compile:file(filename:join(Root, Database), [binary]),
    {module, cli_example_db} = code:load_binary(cli_example_db, Database, Beam),
    try
        ?assertMatch(#{models := [cli_example_book, cli_example_member],
            database := _}, cli_example_db:options())
    after
        code:delete(cli_example_db), code:purge(cli_example_db)
    end
end).

custom_supervision_requires_manual_database_test() -> with_project(fun(Root) ->
    Path = "src/cli_example.erl",
    Original = read(Root, Path),
    Source = <<Original/binary, "\nchildren() -> [my_worker:child_spec()].\n">>,
    ok = write(Root, Path, Source),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "member", #{fields => ["name:text"], path => "/members"})),
    ?assertEqual(Source, read(Root, Path))
end).

manual_setup_preserves_computed_configuration_test() -> with_project(fun(Root) ->
    Source = ~"-module(cli_example).\n-export([routes/0, config/0]).\nroutes() -> [].\nconfig() -> application:get_env(cli_example, configuration, #{}).\n",
    ok = write(Root, "src/cli_example.erl", Source),
    Before = snapshot(Root),
    Options = #{fields => ["name:text"], path => "/members"},
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "member", Options)),
    ?assertEqual(Before, snapshot(Root)),
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "member", Options#{manual_setup => true}),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(without_source(Before), without_source(snapshot(Root))),
    Updated = read(Root, "src/cli_example.erl"),
    ?assertNotEqual(nomatch, binary:match(Updated,
        ~"config() -> application:get_env(cli_example, configuration, #{}).")),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"cli_example_member_page")),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"cli_example_db:options()")),
    ?assert(filelib:is_file(filename:join(Root, "src/cli_example_member.erl"))),
    ?assertNot(filelib:is_dir(filename:join(Root, "data")))
end).

manual_setup_with_manual_wiring_preserves_app_test() -> with_project(fun(Root) ->
    Source = ~"-module(cli_example).\n-export([routes/0, config/0]).\nroutes() -> application:get_env(cli_example, routes, []).\nconfig() -> application:get_env(cli_example, configuration, #{}).\n",
    ok = write(Root, "src/cli_example.erl", Source),
    ok = write(Root, "src/cli_example_db.erl", ~"%% Existing application-owned backend.\n"),
    Before = snapshot(Root),
    Options = #{fields => ["name:text"], path => "/members", manual_setup => true,
        no_route => true, manual_database => true},
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "member", Options),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(Before, snapshot(Root)),
    ?assertEqual(~"%% Existing application-owned backend.\n", read(Root, "src/cli_example_db.erl")),
    ?assert(filelib:is_file(filename:join(Root, "src/cli_example_member.erl")))
end).

manual_setup_preserves_scripted_application_manifest_test() -> with_project(fun(Root) ->
    Script = iolist_to_binary(io_lib:format("~tp.~n", [consult(Root, "src/cli_example.app.src")])),
    ok = write(Root, "src/cli_example.app.src.script", Script),
    Before = snapshot(Root),
    Options = #{fields => ["name:text"], path => "/members"},
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "member", Options)),
    ?assertEqual(Before, snapshot(Root)),
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "member", Options#{manual_setup => true}),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(without_source(Before), without_source(snapshot(Root))),
    ?assert(filelib:is_file(filename:join(Root, "src/cli_example_member.erl")))
end).

manual_setup_works_with_shared_build_cli_test() -> with_project(fun(Root) ->
    BuildRoot = filename:dirname(Root),
    BuildConfig = ~"{project_app_dirs, [\"cli_example\"]}.\n{deps, []}.\n",
    ok = write(BuildRoot, "rebar.config", BuildConfig),
    ok = file:delete(filename:join(Root, "rebar.config")),
    ok = write(Root, ".zev", ~"cli_example\nbuild_root=..\n"),
    Before = snapshot(Root),
    Args = ["g", "resource", "member", "name:text", "--path", "/members"],
    {ok, Cwd} = file:get_cwd(),
    try
        ok = file:set_cwd(Root),
        ?assertEqual(1, zev_cli:run(Args, bundle())),
        ?assertEqual(Before, snapshot(Root)),
        ?assertEqual(0, zev_cli:run(Args ++ ["--manual-setup", "--dry-run"], bundle())),
        ?assertEqual(Before, snapshot(Root)),
        ?assertEqual(0, zev_cli:run(Args ++ ["--manual-setup"], bundle())),
        ?assertEqual(without_source(Before), without_source(snapshot(Root))),
        ?assertEqual(BuildConfig, read(BuildRoot, "rebar.config")),
        ?assert(filelib:is_file(filename:join(Root, "src/cli_example_member.erl"))),
        ?assertNot(filelib:is_dir(filename:join(BuildRoot, "src")))
    after file:set_cwd(Cwd) end
end).

live_setup_preserves_config_and_is_idempotent_test() -> with_project(fun(Root) ->
    Source = ~"-module(cli_example).\n-export([routes/0, config/0]).\nroutes() -> [].\nconfig() -> #{sessions => #{store => memory, origin => ~\"https://example.test\"}, static => #{prefix => ~\"/assets\", include => [fun custom:assets/0]}, views => #{layout => ~\"layouts/site\"}}.\n",
    ok = write(Root, "src/cli_example.erl", Source),
    Before = snapshot(Root),
    Plan = plan(Root, [live]),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Deps = proplists:get_value(deps, consult(Root, "rebar.config")),
    {zev, Version} = lists:keyfind(zev, 1, Deps),
    ?assertEqual({zev_live, Version},
        lists:keyfind(zev_live, 1, Deps)),
    ?assertNot(lists:keymember(zev_view, 1, Deps)),
    ?assertNot(lists:keymember(zev_mustache, 1, Deps)),
    Config = app_config(Root),
    ?assertMatch(#{sessions := #{origin := ~"https://example.test"},
        static := #{prefix := ~"/assets", include := [_, _]}, views := #{layout := ~"layouts/site"}}, Config),
    ?assertEqual([], plan(Root, [live]))
end).

live_refusals_and_manual_generation_test() -> with_project(fun(Root) ->
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <- [
        ["add", "live", "--force"], ["g", "live", "greeting", "--unknown"]]],
    [?assertEqual({generate, "live", "greeting", #{path => "/greeting", no_route => true, manual_setup => true}},
        zev_cli:parse([Alias, "live", "greeting", "--path", "/greeting", "--no-route", "--manual-setup"])) || Alias <- ["g", "generate"]],
    [begin
        Source = iolist_to_binary(["-module(cli_example).\n-export([routes/0, config/0]).\nroutes() -> [].\nconfig() -> ", Config, ".\n"]),
        ok = write(Root, "src/cli_example.erl", Source),
        Before = snapshot(Root),
        ?assertThrow({cli_error, _}, plan(Root, [live])),
        ?assertEqual(Before, snapshot(Root))
    end || Config <- ["#{sessions => false}", "#{static => false}", "#{static => #{include => custom()}}",
        "application:get_env(cli_example, config, #{})"]],
    {Manual, Instructions} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting",
        #{path => "/greeting", no_route => true, manual_setup => true}),
    Text = iolist_to_binary(Instructions),
    ?assertNotEqual(nomatch, binary:match(Text, ~"zev_live:components(cli_example_greeting_live,")),
    ?assertNotEqual(nomatch, binary:match(Text, ~"rebar3 upgrade zev_mustache,zev_view")),
    ?assertEqual(3, length(Manual)),
    ?assertMatch({create, _, _, _}, lists:keyfind("priv/views/greeting.mustache", 2, Manual)),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting", #{path => "/:id"}))
end).

live_component_without_route_or_layout_test() -> with_project(fun(Root) ->
    Source = ~"""
        -module(cli_example).
        -export([routes/0, config/0]).
        routes() -> custom:routes().
        config() -> #{views => false}.
        """,
    ok = write(Root, "src/cli_example.erl", Source),
    ok = write(Root, "rebar.lock", ~"{\"1.2.0\", []}.\n"),
    {generate, "live", "greeting", Options} = zev_cli:parse(["g", "live", "greeting"]),
    {Plan, Instructions} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting", Options),
    ?assertEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"rebar3 upgrade")),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"zev_live:component(Ctx)")),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"{{{live}}}")),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assert(filelib:is_file(filename:join(Root, "src/cli_example_greeting_live.erl"))),
    ?assert(filelib:is_file(filename:join(Root, "test/cli_example_greeting_live_tests.erl"))),
    ?assertNot(filelib:is_file(filename:join(Root, "priv/views/greeting.mustache"))),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example.erl"), ~"routes() -> custom:routes().")),
    ?assertMatch(#{sessions := #{store := memory}, static := #{include := [_]},
        views := false}, app_config(Root)),
    ?assertEqual([], plan(Root, [live]))
end).

live_host_requires_template_discovery_test() -> with_project(fun(Root) ->
    [begin
        Source = iolist_to_binary(["-module(cli_example).\nroutes() -> [].\nconfig() -> ", Config, ".\n"]),
        ok = write(Root, "src/cli_example.erl", Source),
        Before = snapshot(Root),
        ?assertThrow({cli_error, _}, zev_cli_generate:plan("live", bundle(), Root,
            "cli_example", "greeting", #{path => "/greeting"})),
        %% A component placed by the application needs no generated template.
        {_, _} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting", #{}),
        ?assertEqual(Before, snapshot(Root))
    end || Config <- [
        "#{views => false}",
        "#{views => #{engine => other}}",
        ~S|#{views => #{directory => "priv/templates"}}|,
        "#{views => #{directory => custom:directory()}}",
        "#{views => #{engines => #{mustache => custom:renderer()}}}",
        "#{views => #{engines => #{mustache => {zev_mustache, #{templates => #{}}}}}}",
        "#{views => #{engines => #{mustache => {my_renderer, #{}}}}}",
        "#{views => custom:settings()}"
    ]]
end).

live_host_uses_mustache_without_layout_test() -> with_project(fun(Root) ->
    Source = ~"""
        -module(cli_example).
        routes() -> [].
        config() -> #{views => #{layout => false, directory => ~"priv/views",
            engines => #{mustache => {zev_mustache, #{}}, mail => {custom, #{}}}}}.
        """,
    ok = write(Root, "src/cli_example.erl", Source),
    {Plan, _} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "shared/clock", #{path => "/time"}),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assert(filelib:is_file(filename:join(Root, "priv/views/shared/clock.mustache"))),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example.erl"),
        ~"{get, ~\"/time\", [zev:browser()], zev_view:page(~\"shared/clock\")}"))
end).

live_host_template_collision_is_atomic_test() -> with_project(fun(Root) ->
    ok = write(Root, "priv/views/greeting.mustache", ~"Original"),
    Before = snapshot(Root),
    {Plan, _} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting", #{path => "/hello"}),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(Before, snapshot(Root)),
    ?assertEqual(~"Original", read(Root, "priv/views/greeting.mustache")),
    ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_greeting_live.erl")))
end).

live_generation_registers_get_and_reserves_post_test() -> with_project(fun(Root) ->
    Before = snapshot(Root),
    {Plan, _} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting", #{path => "/greeting"}),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Source = read(Root, "src/cli_example.erl"),
    [?assertNotEqual(nomatch, binary:match(Source, Text)) || Text <- [
        ~" ++ zev_live:components(cli_example_greeting_live, [",
        ~"{get, ~\"/greeting\", [zev:browser()], zev_view:page(~\"greeting\")}"]],
    ?assertEqual(~"""
        {{{live}}}
        <script src="{{#asset}}zev-live.js{{/asset}}" defer></script>

        """, read(Root, "priv/views/greeting.mustache")),
    ?assertEqual(nomatch, binary:match(Source, ~"{post,")),
    ?assert(filelib:is_file(filename:join(Root, "test/cli_example_greeting_live_tests.erl"))),
    ?assertEqual([], plan(Root, [live])),
    [?assertThrow({cli_error, _}, zev_cli_generate:plan("route", bundle(), Root, "cli_example",
        "duplicate", #{method => Method, path => "/greeting"})) || Method <- ["GET", "POST"]],
    {Page, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}),
    ok = zev_cli_files:apply(Root, Page, existing, false),
    {Second, _} = zev_cli_generate:plan("live", bundle(), Root, "cli_example", "note", #{path => "/note"}),
    ok = zev_cli_files:apply(Root, Second, existing, false),
    ?assertMatch(#{static := #{include := [_]}}, app_config(Root))
end).

live_host_rejects_existing_get_or_post_test() -> with_project(fun(Root) ->
    [begin
        Source = iolist_to_binary(["-module(cli_example).\nroutes() -> [{", Method,
            ", ~\"/greeting\", fun existing:handle/1}].\n"]),
        ok = write(Root, "src/cli_example.erl", Source),
        ?assertThrow({cli_error, _}, zev_cli_generate:plan("live", bundle(), Root,
            "cli_example", "greeting", #{path => "/greeting", manual_setup => true}))
    end || Method <- ["get", "post"]]
end).

live_group_requires_explicit_route_choice_test() -> with_project(fun(Root) ->
    Source = ~"-module(cli_example).\n-export([routes/0, config/0]).\nroutes() -> zev_web:group([fun auth:check/2], [{get, ~\"/private\", fun handler:get/1}]).\nconfig() -> #{views => #{layout => ~\"layouts/site\"}}.\n",
    ok = write(Root, "src/cli_example.erl", Source),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("live", bundle(), Root,
        "cli_example", "greeting", #{path => "/greeting"})),
    ?assertEqual(Before, snapshot(Root)),
    {Plan, Instructions} = zev_cli_generate:plan("live", bundle(), Root,
        "cli_example", "greeting", #{path => "/greeting", no_route => true}),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"zev:browser()")),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assert(filelib:is_file(filename:join(Root, "priv/views/greeting.mustache"))),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example.erl"),
        ~"routes() -> zev_web:group([fun auth:check/2], [{get, ~\"/private\", fun handler:get/1}])."))
end).

plan(Root, Features) ->
    {Files, _} = zev_cli_optional:plan(#{root => Root, build_root => Root, app => "cli_example"}, Features, []),
    Files.
bundle() -> filename:dirname(code:priv_dir(zev_cli)).
read(Root, Path) -> zev_cli_files:read(filename:join(Root, Path)).
write(Root, Path, Data) -> file:write_file(filename:join(Root, Path), Data).
consult(Root, Path) -> {ok, Terms} = file:consult(filename:join(Root, Path)), Terms.
snapshot(Root) -> [{Path, file:read_file(filename:join(Root, Path))} || Path <-
    ["rebar.config", ".gitignore", "src/cli_example.erl", "src/cli_example.app.src",
        "src/cli_example.app.src.script", "relx.config", "config/sys.config", "config/development.config",
        "config/sys.config.src", "config/release.config.example"]].
without_source(Snapshot) -> lists:keydelete("src/cli_example.erl", 1, Snapshot).
app_config(Root) ->
    {ok, cli_example, Beam} = compile:file(filename:join(Root, "src/cli_example.erl"), [binary]),
    {module, cli_example} = code:load_binary(cli_example, "cli_example.erl", Beam),
    try cli_example:config()
    after code:purge(cli_example), code:delete(cli_example), code:purge(cli_example) end.
%% Apps created before the package registry pin Git releases.
with_git_project(Fun) -> with_project(fun(Root) ->
    Git = re:replace(read(Root, "rebar.config"), ~B/\{(zev\w*), "~> ([^"]+)"\}/,
        ~B'{\1, {git_subdir, "git@github.com:hegyessy/zev.git", {tag, "v\2"}, "apps/\1"}}', [global, {return, binary}]),
    ok = write(Root, "rebar.config", Git),
    Fun(Root)
end).

with_project(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-optional-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    try
        {Root, Plan} = zev_cli_scaffold:new(bundle(), Dir, "cli_example"),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        Fun(Root)
    after file:del_dir_r(Dir) end.

channels_and_api_test() -> with_project(fun(Root) ->
    {add_optional, channels, _} = zev_cli:parse(["add", "channels"]),
    Generate = fun(Args) ->
        {generate, Kind, Name, Options} = zev_cli:parse(["g" | Args]),
        zev_cli_generate:plan(Kind, bundle(), Root, "cli_example", Name, Options)
    end,
    Before = snapshot(Root),
    {Channel, _} = Generate(["channel", "updates", "--dry-run"]),
    ok = zev_cli_files:apply(Root, Channel, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Channel, existing, false),
    ?assertEqual([], plan(Root, [channels])),
    {Api, _} = Generate(["api", "messages"]),
    ok = zev_cli_files:apply(Root, Api, existing, false),
    Source = read(Root, "src/cli_example.erl"),
    [?assertNotEqual(nomatch, binary:match(Source, Text)) ||
        Text <- [~"/socket/updates", ~"/api/messages", ~"cli_example_messages_api:post/1"]],
    ?assertThrow({cli_error, _}, Generate(["api", "other", "--path", "/socket/updates"])),
    ?assertThrow({cli_error, _}, Generate(["channel", "other", "--path", "/../bad"])),
    ?assertThrow({cli_error, _}, Generate(["api", "other", "--manual-setup"])),
    {Detached, _} = Generate(["api", "admin/updates", "--no-route"]),
    ?assertEqual(2, length(Detached)),
    ?assertMatch({create, _, _, _}, lists:keyfind("src/cli_example_admin_updates_api.erl", 2, Detached)),
    {Files, _} = Generate(["channel", "other", "--manual-setup", "--no-route"]),
    ?assertEqual(2, length(Files))
end).
