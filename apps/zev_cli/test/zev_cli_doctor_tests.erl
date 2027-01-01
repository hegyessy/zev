-module(zev_cli_doctor_tests).
-include_lib("eunit/include/eunit.hrl").

read_only_cold_and_broken_project_test() -> with_fixture(fun(Bundle, Root, _) ->
    write(Root, "src/broken.erl", <<"this cannot compile\n">>),
    write(Root, "rebar.lock", <<"{\"1.2.0\", [{<<\"zev_cli\">>, {git_subdir, \"unused\", {ref, \"locked-sha\"}, \"apps/zev_cli\"}, 0}]}.\n">>),
    Before = files(Root),
    Rows = zev_cli_doctor:inspect(Bundle, Root),
    ?assertEqual(1, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "CLI (project)", "unavailable")),
    ?assert(has(Rows, "Library zev_cli", "locked locked-sha")),
    ?assert(has(Rows, "Library zev_cli", "loaded in doctor VM not loaded")),
    ?assert(has(Rows, "Deno", "unused")),
    ?assert(has(Rows, "Git access", "ok")),
    ?assert(has(Rows, "Upgrade advice", "run zev registry")),
    ?assertNot(has(Rows, "Upgrade advice", "run zev upgrade")),
    ?assertEqual(Before, files(Root))
end).

script_and_version_mismatches_test() -> with_fixture(fun(Bundle, Root, _) ->
    write(Root, "rebar.config.script", <<"[{deps, [{zev_cli, {git_subdir, \"file:///unused\", {tag, \"v0.1.0-alpha.8\"}, \"apps/zev_cli\"}}, {zev_tailwind, {git_subdir, \"file:///unused\", {tag, \"v0.1.0-alpha.7\"}, \"apps/zev_tailwind\"}}]}].\n">>),
    write(Root, "_build/default/lib/zev_cli/apps/zev_cli/src/zev_cli.app.src", app(zev_cli, "0.1.0-alpha.9")),
    Rows = zev_cli_doctor:inspect(Bundle, Root),
    ?assertEqual(1, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Configuration", "trusted project code")),
    ?assert(has(Rows, "Library zev_tailwind", "declared v0.1.0-alpha.7")),
    ?assert(has(Rows, "Library releases", "mismatched")),
    ?assert(has(Rows, "Library releases", "run zev registry")),
    ?assertMatch({error, _, _}, lists:keyfind("Library zev_cli", 2, Rows))
end).

registry_versions_test() -> with_fixture(fun(Bundle, Root, _) ->
    write(Root, "rebar.config", <<"{deps, [{zev_cli, \"~> 0.10.0\"}, {zev_tailwind, \"~> 0.10.0\"}]}.\n">>),
    write(Root, "_build/default/lib/zev_cli/src/zev_cli.app.src", app(zev_cli, "0.10.2")),
    write(Root, "_build/default/lib/zev_cli/ebin/zev_cli.app", app(zev_cli, "0.10.2")),
    write(Root, "_build/default/lib/zev_tailwind/ebin/zev_tailwind.app", app(zev_tailwind, "0.11.0")),
    Rows = zev_cli_doctor:inspect(Bundle, Root),
    ?assert(has(Rows, "CLI (project)", "0.10.2")),
    %% A newer patch satisfies the requirement; a newer minor does not.
    ?assertMatch({ok, _, _}, lists:keyfind("Library zev_cli", 2, Rows)),
    ?assertMatch({error, _, _}, lists:keyfind("Library zev_tailwind", 2, Rows)),
    write(Root, "rebar.config", <<"{deps, [{zev_cli, \"~> 0.10.0\"}, {zev_tailwind, \"~> 0.9.0\"}]}.\n">>),
    ?assert(has(zev_cli_doctor:inspect(Bundle, Root), "Library releases", "run zev upgrade"))
end).

configured_ssh_command_test() ->
    Git = os:find_executable("git"),
    with_fixture(fun(_, Root, _) ->
        Vars = ["GIT_SSH_COMMAND", "GIT_SSH", "DOCTOR_SSH_ARGS", "DOCTOR_SSH_REPOSITORY"],
        Old = [{V, os:getenv(V)} || V <- Vars],
        try
            os:unsetenv("GIT_SSH_COMMAND"), os:unsetenv("GIT_SSH"),
            Remote = filename:join(Root, "remote.git"),
            ArgsFile = filename:join(Root, "ssh-arguments"),
            Wrapper = filename:join(Root, "configured-ssh"),
            write(Root, "configured-ssh", ["#!/bin/sh\n",
                "[ \"$1\" != -G ] || exit 0\n",
                "printf '%s\\n' \"$@\" > \"$DOCTOR_SSH_ARGS\"\n",
                "exec '", Git, "' upload-pack \"$DOCTOR_SSH_REPOSITORY\"\n"]),
            ok = file:change_mode(Wrapper, 8#755),
            git(Git, ["init", "-q", "--bare", Remote], Root),
            git(Git, ["init", "-q"], Root),
            git(Git, ["config", "core.sshCommand", "'" ++ Wrapper ++ "' -i doctor-key"], Root),
            os:putenv("DOCTOR_SSH_ARGS", ArgsFile), os:putenv("DOCTOR_SSH_REPOSITORY", Remote),
            ?assertMatch({ok, "Git access", _}, zev_cli_doctor:git_check(Git,
                "ssh://doctor.invalid/repository.git", Root)),
            {ok, Selected} = file:read_file(ArgsFile),
            ?assertNotEqual(nomatch, binary:match(Selected, <<"doctor-key">>)),
            ?assertNotEqual(nomatch, binary:match(Selected, <<"git-upload-pack">>))
        after [restore(V, Value) || {V, Value} <- Old] end
    end).

git(Exe, Args, Root) ->
    Port = open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout, {cd, Root}, {args, Args}]),
    git_result(Port).
git_result(Port) -> receive
    {Port, {data, _}} -> git_result(Port);
    {Port, {exit_status, 0}} -> ok;
    {Port, {exit_status, Status}} -> error({git_failed, Status})
after 3000 -> try port_close(Port) catch error:badarg -> ok end, error(git_timeout)
end.

required_and_unused_tools_test() -> with_fixture(fun(Bundle, Root, Bin) ->
    write(Root, "_build/default/lib/zev_cli/apps/zev_cli/src/zev_cli.app.src", app(zev_cli, "0.1.0-alpha.8")),
    Rows = zev_cli_doctor:inspect(Bundle, Root),
    ?assertEqual(0, zev_cli_doctor:status(Rows)),
    write(Root, "deno.json", <<"{}">>),
    ?assertEqual(1, zev_cli_doctor:status(zev_cli_doctor:inspect(Bundle, Root))),
    write(Bin, "deno", <<"#!/bin/sh\necho deno 2.9.0\n">>),
    ok = file:change_mode(filename:join(Bin, "deno"), 8#755),
    ?assertEqual(0, zev_cli_doctor:status(zev_cli_doctor:inspect(Bundle, Root))),
    ok = file:delete(filename:join(Bin, "rebar3")),
    ?assertEqual(1, zev_cli_doctor:status(zev_cli_doctor:inspect(Bundle, Root)))
end).

separate_repository_release_is_not_a_mismatch_test() -> with_fixture(fun(Bundle, Root, _) ->
    write(Root, "rebar.config", <<"{deps, [{zev_cli, {git_subdir, \"git@github.com:hegyessy/zev.git\", {tag, \"v0.1.0-alpha.8\"}, \"apps/zev_cli\"}}, "
        "{zev_extra, {git, \"git@github.com:example/zev_extra.git\", {tag, \"v0.1.0\"}}}]}.\n">>),
    Rows = zev_cli_doctor:inspect(Bundle, Root),
    ?assertNot(has(Rows, "Library releases", "mismatched declared releases"))
end).

%% Doctor runs where the command was typed. A folder named .zev above that
%% place is not a project, so there is no project configuration to fail.
marker_folder_is_not_a_project_test() -> with_fixture(fun(Bundle, Root, _) ->
    Stray = filename:join(filename:dirname(Root), "stray"), Below = filename:join(Stray, "work"),
    ok = filelib:ensure_dir(filename:join(Stray, ".zev/placeholder")), ok = filelib:ensure_dir(filename:join(Below, "placeholder")),
    {ok, Cwd} = file:get_cwd(),
    ok = file:set_cwd(Below),
    try ?assertEqual(0, zev_cli_doctor:run(Bundle)) after ok = file:set_cwd(Cwd) end
end).

%% Doctor shares upgrade's Git runner: a refused prompt is named as what it is.
git_that_would_prompt_is_named_test() -> with_fixture(fun(Bundle, Root, Bin) ->
    write(Bin, "git", ~"""
        #!/bin/sh
        echo "fatal: could not read Username for 'https://example.invalid': terminal prompts disabled" >&2
        exit 128

        """),
    write(Root, "rebar.config", <<"{deps, [{zev_cli, {git, \"https://user:secret-password@example.invalid/zev.git\", {tag, \"v0.1.0-alpha.8\"}}}]}.\n">>),
    Rows = zev_cli_doctor:inspect(Bundle, Root),
    ?assertEqual(1, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Git access", "needs credentials Git could not supply without asking")),
    ?assertNot(has(Rows, "Git access", "secret-password"))
end).

failed_git_does_not_print_credentials_test() -> with_fixture(fun(Bundle, Root, Bin) ->
    write(Bin, "git", <<"#!/bin/sh\necho secret-password >&2\nexit 1\n">>),
    write(Root, "rebar.config", <<"{deps, [{zev_cli, {git, \"https://user:secret-password@example.invalid/zev.git?token=another-secret\", {tag, \"v0.1.0-alpha.8\"}}}]}.\n">>),
    Rows = zev_cli_doctor:inspect(Bundle, Root),
    ?assertEqual(1, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Git access", "[redacted]@example.invalid/zev.git")),
    Printed = iolist_to_binary([D || {_, _, D} <- Rows]),
    ?assertEqual(nomatch, binary:match(Printed, <<"secret-password">>)),
    ?assertEqual(nomatch, binary:match(Printed, <<"another-secret">>))
end).

tailwind_checksum_and_missing_cache_test() -> with_fixture(fun(_, Root, _) ->
    Data = <<"verified compiler bytes">>,
    Asset = zev_cli_doctor:platform(),
    Config = #{version => "4.3.3", checksums => #{Asset => binary:encode_hex(crypto:hash(sha256, Data), lowercase)}},
    write(Root, "tailwind.config", io_lib:format("~tp.~n", [Config])),
    ?assertMatch({error, _, _}, zev_cli_doctor:tailwind(Root)),
    Path = filename:join(["_build/tailwind/4.3.3", Asset]),
    write(Root, Path, Data),
    ok = file:change_mode(filename:join(Root, Path), 8#755),
    ?assertMatch({ok, _, _}, zev_cli_doctor:tailwind(Root)),
    write(Root, Path, <<"corrupted">>),
    ?assertMatch({error, _, _}, zev_cli_doctor:tailwind(Root))
end).

package_stamp_test() -> with_fixture(fun(Bundle, _, _) ->
    ?assertEqual(unverified, zev_cli_doctor:package(Bundle)),
    Name = "zev_cli.app.src",
    {ok, Bytes} = file:read_file(filename:join([Bundle, "src", Name])),
    Stamp = #{revision => "fixture-revision", files => [{Name, crypto:hash(sha256, Bytes)}]},
    write(Bundle, "source-stamp.term", io_lib:format("~tp.~n", [Stamp])),
    ?assertEqual({ok, "fixture-revision"}, zev_cli_doctor:package(Bundle)),
    write(Bundle, "src/zev_cli.app.src", app(zev_cli, "0.0.0")),
    ?assertMatch({error, _}, zev_cli_doctor:package(Bundle))
end).

shared_build_root_test() -> with_fixture(fun(Bundle, Root, _) ->
    AppRoot = filename:join(Root, "docs/site"),
    write(AppRoot, ".zev", <<"doctor_docs\nbuild_root=../..\n">>),
    write(Root, "apps/zev_cli/src/zev_cli.app.src", app(zev_cli, "0.1.0-alpha.8")),
    Rows = zev_cli_doctor:inspect(Bundle, AppRoot),
    ?assertEqual(0, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Project", AppRoot)),
    ?assert(has(Rows, "Build root", Root)),
    ?assert(has(Rows, "CLI (project)", filename:join(Root, "apps/zev_cli"))),
    ?assert(has(Rows, "Library zev_cli", "declared v0.1.0-alpha.8")),
    ?assert(has(Rows, "Library zev_cli", "available 0.1.0-alpha.8")),
    %% Tailwind belongs to the source app, whereas rebar dependencies and hooks
    %% belong to the shared build. A missing app-local compiler must be visible.
    write(AppRoot, "tailwind.config", io_lib:format("~tp.~n", [#{version => "4.3.3", checksums =>
        #{zev_cli_doctor:platform() => <<"unused">>}}])),
    ?assertEqual(1, zev_cli_doctor:status(zev_cli_doctor:inspect(Bundle, AppRoot))),
    write(AppRoot, ".zev", <<"doctor_docs\nbuild_root=/invalid\n">>),
    Invalid = zev_cli_doctor:inspect(Bundle, AppRoot),
    ?assertMatch({error, _, _}, lists:keyfind("Project configuration", 2, Invalid))
end).

release_config_plain_file_evidence_is_read_only_test() -> with_fixture(fun(_, Root, _) ->
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"data/development\"}]},{private_app,[{password,\"doctor-secret\"}]}].\n">>),
    Config = data_config([{sys_config, "config/sys.config"}]),
    Before = files(Root),
    Rows = zev_cli_doctor:release_config(Root, Config),
    ?assertEqual(0, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Release configuration", "same plain file")),
    ?assert(has(Rows, "Release storage", "relative Mnesia directory")),
    ?assertNot(has(Rows, "Release storage", "data/development")),
    ?assertNot(has(Rows, "", "doctor-secret")),
    ?assertEqual(Before, files(Root)),
    ?assert(has(zev_cli_doctor:release_config(Root, data_config([])),
        "Release configuration", "same plain file")),
    CustomShell = [{shell, [{config, "config/custom.config"}]} | proplists:delete(shell, data_config([]))],
    write(Root, "config/custom.config", <<"[{mnesia,[{dir,\"data/development\"}]}].\n">>),
    ?assert(has(zev_cli_doctor:release_config(Root, CustomShell), "Release configuration", "different files")),
    ok = file:delete(filename:join(Root, "config/sys.config")),
    ?assert(has(zev_cli_doctor:release_config(Root, CustomShell), "Release configuration", "not selected")),
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"data/development\"}]}].\n">>),
    write(Root, "config/release.config", <<"[{mnesia,[{dir,\"/absolute/store\"}]}].\n">>),
    Different = zev_cli_doctor:release_config(Root, data_config([{sys_config, "config/release.config"}])),
    ?assert(has(Different, "Release configuration", "different files")),
    ?assert(has(Different, "Release storage", "initialization are not checked"))
end).

release_config_missing_unreadable_and_invalid_files_test() -> with_fixture(fun(_, Root, _) ->
    Missing = zev_cli_doctor:release_config(Root, data_config([{sys_config, "config/missing.config"}])),
    ?assertMatch({error, _, _}, lists:keyfind("Release configuration", 2, Missing)),
    ?assert(has(Missing, "Shell configuration", "missing")),
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"data/development\"}]}].\n">>),
    %% Opening a directory as a plain config file fails without relying on
    %% permission bits (the suite can also be run by a privileged user).
    Unreadable = zev_cli_doctor:release_config(Root, data_config([{sys_config, "config"}])),
    ?assert(has(Unreadable, "Release configuration", "cannot be read")),
    write(Root, "config/invalid.config", <<"[{mnesia,[{dir,\"parser-secret\"}]}\n">>),
    Invalid = zev_cli_doctor:release_config(Root, data_config([{sys_config, "config/invalid.config"}])),
    ?assert(has(Invalid, "Release configuration", "not a valid")),
    ?assertNot(has(Invalid, "", "parser-secret")),
    write(Root, "config/invalid.config", <<"[invalid_application_config].\n">>),
    ?assertEqual(1, zev_cli_doctor:status(zev_cli_doctor:release_config(Root,
        data_config([{sys_config, "config/invalid.config"}]))))
end).

release_config_custom_choices_are_bounded_test() -> with_fixture(fun(_, Root, _) ->
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"data/development\"}]}].\n">>),
    Source = zev_cli_doctor:release_config(Root, data_config([
        {sys_config, "missing-but-overridden.config"}, {sys_config_src, "config/release.config.src"}])),
    ?assertEqual(0, zev_cli_doctor:status(Source)),
    ?assert(has(Source, "Release configuration", "expanded release configuration is not inspected")),
    ?assertNot(has(Source, "Release configuration", "missing")),
    Disabled = zev_cli_doctor:release_config(Root, data_config([{sys_config, false}])),
    ?assertEqual(0, zev_cli_doctor:status(Disabled)),
    ?assert(has(Disabled, "Release configuration", "explicitly disabled")),
    Profile = data_config([]) ++ [{profiles, [{prod, [{relx, [{sys_config_src, "private.src"}]}]}]}],
    ProfileRows = zev_cli_doctor:release_config(Root, Profile),
    ?assertEqual(0, zev_cli_doctor:status(ProfileRows)),
    ?assert(has(ProfileRows, "Release configuration", "profile prod")),
    ?assertNot(has(ProfileRows, "Release configuration", "not selected")),
    write(Root, "rebar.config.script", <<"%% unrelated trusted script\n">>),
    Unrelated = data_config([{sys_config, "config/sys.config"}]) ++
        [{profiles, [{test, [{relx, [{dev_mode, true}]}]}]}],
    ?assert(has(zev_cli_doctor:release_config(Root, Unrelated), "Release configuration", "same plain file")),
    ?assertNot(has(zev_cli_doctor:release_config(Root, Unrelated), "Release configuration", "not verified"))
end).

release_config_implicit_source_has_precedence_test() -> with_fixture(fun(_, Root, _) ->
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"data/development\"}]}].\n">>),
    write(Root, "config/sys.config.src", <<"this template is not evaluated by doctor">>),
    Rows = zev_cli_doctor:release_config(Root, data_config([])),
    ?assertEqual(0, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Release configuration", "expanded release configuration is not inspected")),
    ?assertNot(has(Rows, "Release configuration", "same plain file")),
    ?assertNot(has(Rows, "Release storage", "relative Mnesia directory"))
end).

sqlite_configuration_does_not_require_mnesia_test() -> with_fixture(fun(_, Root, _) ->
    Before = files(Root),
    Rows = zev_cli_doctor:release_config(Root, [{deps, [zev_store, zev_sqlite]}]),
    ?assertEqual(0, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Release storage", "ZEV_DATABASE")),
    ?assertNot(has(Rows, "", "Mnesia")),
    ?assertEqual([], zev_cli_doctor:release_config(Root, [{deps, [zev_store]}])),
    ?assertEqual(Before, files(Root))
end).

release_config_only_reports_data_projects_test() -> with_fixture(fun(_, Root, _) ->
    ?assertEqual([], zev_cli_doctor:release_config(Root,
        [{shell, [{config, "missing.config"}]}, {relx, [{sys_config, "also-missing.config"}]}])),
    write(Root, "config/sys.config", <<"[{mnesia,[]}].\n">>),
    Rows = zev_cli_doctor:release_config(Root, [{relx, [{sys_config, "config/sys.config"}]}]),
    ?assert(has(Rows, "Release storage", "no explicit Mnesia directory"))
end).

release_config_includes_and_binary_directory_are_valid_test() -> with_fixture(fun(_, Root, _) ->
    write(Root, "config/sys.config", <<"[\"private.config\"].\n">>),
    Includes = zev_cli_doctor:release_config(Root, data_config([])),
    ?assertEqual(0, zev_cli_doctor:status(Includes)),
    ?assert(has(Includes, "Release configuration", "combined configuration is not inspected")),
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,<<\"/absolute/store\">>}]}].\n">>),
    ?assert(has(zev_cli_doctor:release_config(Root, data_config([])), "Release storage", "absolute Mnesia directory"))
end).

release_config_rows_are_included_in_inspect_test() -> with_fixture(fun(Bundle, Root, _) ->
    write(Root, "rebar.config", io_lib:format("~tp.~n", [{deps, [zev_session_mnesia]}])),
    ?assert(has(zev_cli_doctor:inspect(Bundle, Root), "Release configuration", "no plain shell or release config"))
end).

release_config_profile_does_not_fail_inactive_base_test() -> with_fixture(fun(_, Root, _) ->
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"data/development\"}]}].\n">>),
    write(Root, "config/prod.config", <<"[{mnesia,[{dir,\"/absolute/store\"}]}].\n">>),
    Config = data_config([{sys_config, "missing-base.config"}]) ++
        [{profiles, [{prod, [{relx, [{sys_config, "config/prod.config"}]}]}]}],
    Before = files(Root),
    Rows = zev_cli_doctor:release_config(Root, Config),
    ?assertEqual(0, zev_cli_doctor:status(Rows)),
    ?assert(has(Rows, "Release configuration", "profile prod")),
    ?assertNot(has(Rows, "Release configuration", "missing")),
    ?assertNot(has(Rows, "Release storage", "")),
    ?assertEqual(Before, files(Root))
end).

release_config_embedded_selection_is_not_certified_test() -> with_fixture(fun(_, Root, _) ->
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"/absolute/store\"}]}].\n">>),
    Overrides = [{release, {prod, "1"}, [doctor_app], [{sys_config, "config/prod.config"}]},
        {release, {prod, "1"}, {extend, base}, [doctor_app], [{sys_config_src, "private.src"}]}],
    lists:foreach(fun(Override) ->
        Rows = zev_cli_doctor:release_config(Root,
            data_config([{sys_config, "missing-base.config"}, Override])),
        ?assertEqual(0, zev_cli_doctor:status(Rows)),
        ?assert(has(Rows, "Release configuration", "per-release config selection")),
        ?assertNot(has(Rows, "Release configuration", "missing")),
        ?assertNot(has(Rows, "Release configuration", "same plain file")),
        ?assertNot(has(Rows, "Release storage", ""))
    end, Overrides),
    Ordinary = {release, {prod, "1"}, [doctor_app], [{dev_mode, false}]},
    ?assert(has(zev_cli_doctor:release_config(Root,
        data_config([{sys_config, "config/sys.config"}, Ordinary])),
        "Release configuration", "same plain file"))
end).

release_config_external_relx_is_not_certified_test() -> with_fixture(fun(_, Root, _) ->
    write(Root, "config/sys.config", <<"[{mnesia,[{dir,\"data/development\"}]}].\n">>),
    %% Doctor establishes selection without consulting the external terms.
    write(Root, "relx.config", <<"{sys_config,\"private-production.config\"}.\n">>),
    Empty = data_config([]),
    Before = files(Root),
    lists:foreach(fun(Config) ->
        Rows = zev_cli_doctor:release_config(Root, Config),
        ?assertEqual(0, zev_cli_doctor:status(Rows)),
        ?assert(has(Rows, "Release configuration", "external relx.config selected")),
        ?assertNot(has(Rows, "Release configuration", "missing")),
        ?assertNot(has(Rows, "Release configuration", "same plain file")),
        ?assertNot(has(Rows, "Release storage", ""))
    end, [Empty, proplists:delete(relx, Empty)]),
    Explicit = zev_cli_doctor:release_config(Root,
        data_config([{sys_config, "config/sys.config"}])),
    ?assert(has(Explicit, "Release configuration", "same plain file")),
    ?assertNot(has(Explicit, "Release configuration", "external relx.config")),
    ?assertEqual(Before, files(Root))
end).

data_config(Relx) -> [{deps, [zev_session_mnesia]},
    {shell, [{config, "config/sys.config"}]}, {relx, Relx}].

with_fixture(Fun) ->
    Work = filename:join("/tmp", "zev-doctor-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Bundle = filename:join(Work, "installed bundle"), Root = filename:join(Work, "project"), Bin = filename:join(Work, "bin"),
    Path = os:getenv("PATH"), Global = os:getenv("ZEV_DOCTOR_GLOBAL_BUNDLE"),
    try
        write(Bundle, "src/zev_cli.app.src", app(zev_cli, zev_cli:version())),
        write(Root, ".zev", <<"doctor_app\n">>),
        write(Root, "rebar.config", <<"{deps, [{zev_cli, {git_subdir, \"file:///unused\", {tag, \"v0.1.0-alpha.8\"}, \"apps/zev_cli\"}}]}.\n">>),
        [begin write(Bin, Name, Bytes), ok = file:change_mode(filename:join(Bin, Name), 8#755) end ||
            {Name, Bytes} <- [{"rebar3", <<"#!/bin/sh\necho rebar 3.25.0\n">>}, {"git", <<"#!/bin/sh\nexit 0\n">>}]],
        os:putenv("PATH", Bin), os:putenv("ZEV_DOCTOR_GLOBAL_BUNDLE", Bundle),
        Fun(Bundle, Root, Bin)
    after
        restore("PATH", Path), restore("ZEV_DOCTOR_GLOBAL_BUNDLE", Global),
        file:del_dir_r(Work)
    end.
restore(Name, false) -> os:unsetenv(Name);
restore(Name, Value) -> os:putenv(Name, Value).
write(Root, Relative, Bytes) ->
    Path = filename:join(Root, Relative), ok = filelib:ensure_dir(Path), ok = file:write_file(Path, Bytes).
app(Name, Version) -> io_lib:format("{application, ~p, [{vsn, ~tp}]}.~n", [Name, Version]).
files(Root) -> lists:sort(filelib:fold_files(Root, ".*", true,
    fun(P, Acc) -> {ok, Bytes} = file:read_file(P), [{P, Bytes} | Acc] end, [])).
has(Rows, Label, Text) -> lists:any(fun({_, L, D}) ->
    string:find(L, Label) =/= nomatch andalso binary:match(iolist_to_binary(D), list_to_binary(Text)) =/= nomatch
end, Rows).
