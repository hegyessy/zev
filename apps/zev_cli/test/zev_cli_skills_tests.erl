-module(zev_cli_skills_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

-define(CODEX, ".agents/skills/zev-app/").
-define(CLAUDE, ".claude/skills/zev-app/").
-define(MANIFEST, ".zev-skill-manifest").

new_selection_test() -> with_fixture(fun(Bundle, Root) ->
    ?assertEqual([], zev_cli_skills:new(Bundle, none)),
    Codex = zev_cli_skills:new(Bundle, codex),
    Claude = zev_cli_skills:new(Bundle, claude),
    ?assertEqual(Codex ++ Claude, zev_cli_skills:new(Bundle, both)),
    New = filename:join(Root, "new_app"),
    ok = zev_cli_files:apply(New, Codex ++ Claude, new, true),
    ?assertNot(filelib:is_dir(New)),
    ok = zev_cli_files:apply(New, Codex ++ Claude, new, false),
    ?assertEqual(~"initial guidance\n", read(New, ?CODEX ++ "SKILL.md")),
    ?assertEqual(read(New, ?CODEX ++ "SKILL.md"), read(New, ?CLAUDE ++ "SKILL.md"))
end).

install_and_repeat_test() -> with_fixture(fun(Bundle, Root) ->
    put(Root, "AGENTS.md", ~"local agent instructions\n"),
    put(Root, "CLAUDE.md", ~"local Claude instructions\n"),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, install, both, true)),
    ?assertNot(filelib:is_dir(filename:join(Root, ".agents"))),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, install, both, false)),
    First = snapshot(Root),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, install, both, false)),
    ?assertEqual(First, snapshot(Root)),
    ?assertEqual(~"local agent instructions\n", read(Root, "AGENTS.md")),
    ?assertEqual(~"local Claude instructions\n", read(Root, "CLAUDE.md")),
    Manifest = read(Root, ?CODEX ++ ?MANIFEST),
    ?assertMatch({_, _}, binary:match(Manifest, ~"cli\t0.2.0\n")),
    ?assertEqual(Manifest, read(Root, ?CLAUDE ++ ?MANIFEST))
end).

failed_install_can_be_retried_test() -> with_fixture(fun(Bundle, Root) ->
    put(Root, ".claude/keep", ~"existing Claude files\n"),
    put(Root, ".agents/skills/keep", ~"existing Codex files\n"),
    Before = snapshot(Root),
    Claude = filename:join(Root, ".claude"),
    ok = file:change_mode(Claude, 8#555),
    try
        %% Preflight succeeds for both absent skill folders. Codex is written
        %% first; creating the Claude folder then fails on permissions.
        Error = skill_error(fun() -> zev_cli_skills:run(Bundle, Root, install, both, false) end),
        ?assertMatch({_, _}, binary:match(Error, ~"Cannot write ")),
        ?assertMatch({_, _}, binary:match(Error, ~".claude/skills/zev-app/SKILL.md")),
        ?assertNot(filelib:is_dir(filename:join(Root, ?CODEX))),
        ?assertNot(filelib:is_dir(filename:join(Root, ?CLAUDE))),
        ?assertEqual(Before, snapshot(Root)),
        ?assert(filelib:is_dir(filename:join(Root, ".agents/skills")))
    after
        ok = file:change_mode(Claude, 8#755)
    end,
    install(Bundle, Root, both),
    ?assertEqual(~"initial guidance\n", read(Root, ?CODEX ++ "SKILL.md")),
    ?assertEqual(~"initial guidance\n", read(Root, ?CLAUDE ++ "SKILL.md")),
    ?assertEqual(~"existing Claude files\n", read(Root, ".claude/keep")),
    ?assertEqual(~"existing Codex files\n", read(Root, ".agents/skills/keep"))
end).

update_from_supplied_bundle_test() -> with_fixture(fun(Bundle, Root) ->
    install(Bundle, Root, codex),
    put(Root, ?CODEX ++ "custom.md", ~"my local advice\n"),
    put(Bundle, "priv/skills/zev-app/SKILL.md", ~"updated guidance from pinned CLI\n"),
    ok = file:delete(filename:join(Bundle, "priv/skills/zev-app/references/old.md")),
    put(Bundle, "priv/skills/zev-app/references/new.md", ~"new reference\n"),
    put(Bundle, "src/zev_cli.app.src", ~"{application, zev_cli, [{vsn, \"0.3.0\"}]}.\n"),
    Before = snapshot(Root),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, update, installed, true)),
    ?assertEqual(Before, snapshot(Root)),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, install, codex, false)),
    ?assertEqual(Before, snapshot(Root)),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, update, installed, false)),
    ?assertEqual(~"updated guidance from pinned CLI\n", read(Root, ?CODEX ++ "SKILL.md")),
    ?assertEqual(~"new reference\n", read(Root, ?CODEX ++ "references/new.md")),
    ?assertNot(filelib:is_file(filename:join(Root, ?CODEX ++ "references/old.md"))),
    ?assertEqual(~"my local advice\n", read(Root, ?CODEX ++ "custom.md")),
    ?assertNot(filelib:is_dir(filename:join(Root, ".claude"))),
    Updated = snapshot(Root),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, update, installed, false)),
    ?assertEqual(Updated, snapshot(Root))
end).

remove_preserves_custom_files_test() -> with_fixture(fun(Bundle, Root) ->
    install(Bundle, Root, both),
    put(Root, ?CODEX ++ "references/custom.md", ~"keep me\n"),
    Before = snapshot(Root),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, remove, installed, true)),
    ?assertEqual(Before, snapshot(Root)),
    %% Removing does not need the original package or any network access.
    ?assertEqual(0, zev_cli_skills:run("/missing-bundle", Root, remove, installed, false)),
    ?assertEqual([{?CODEX ++ "references/custom.md", ~"keep me\n"}], snapshot(Root)),
    ?assertNot(filelib:is_dir(filename:join(Root, ?CLAUDE))),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, remove, installed, false)),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, install, codex, false))
end).

modified_target_prevents_all_mutation_test() -> with_fixture(fun(Bundle, Root) ->
    install(Bundle, Root, both),
    put(Root, ?CLAUDE ++ "SKILL.md", ~"my edited guidance\n"),
    put(Bundle, "priv/skills/zev-app/SKILL.md", ~"next bundle\n"),
    Before = snapshot(Root),
    [begin
        ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, Action, both, DryRun)),
        ?assertEqual(Before, snapshot(Root))
    end || Action <- [install, update, remove], DryRun <- [true, false]]
end).

modified_file_removed_from_bundle_conflicts_test() -> with_fixture(fun(Bundle, Root) ->
    install(Bundle, Root, codex),
    put(Root, ?CODEX ++ "references/old.md", ~"my changes\n"),
    ok = file:delete(filename:join(Bundle, "priv/skills/zev-app/references/old.md")),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, update, codex, false)),
    ?assertEqual(Before, snapshot(Root))
end).

missing_and_edited_file_recovery_test() -> with_fixture(fun(Bundle, Root) ->
    install(Bundle, Root, codex),
    Original = read(Root, ?CODEX ++ "SKILL.md"),
    ok = file:delete(filename:join(Root, ?CODEX ++ "SKILL.md")),
    Before = snapshot(Root),
    Missing = skill_error(fun() -> zev_cli_skills:run(Bundle, Root, remove, codex, false) end),
    ?assertMatch({_, _}, binary:match(Missing, ~"Skill installation file is missing:")),
    ?assertMatch({_, _}, binary:match(Missing, ~"Restore the original installed bytes")),
    ?assertEqual(Before, snapshot(Root)),
    put(Root, ?CODEX ++ "SKILL.md", Original),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, update, codex, false)),
    put(Root, ?CODEX ++ "SKILL.md", ~"my edits\n"),
    Edited = skill_error(fun() -> zev_cli_skills:run(Bundle, Root, remove, codex, false) end),
    ?assertMatch({_, _}, binary:match(Edited, ~"Back up your edits, restore the original installed bytes")),
    put(Root, ?CODEX ++ "my-skill-backup.md", read(Root, ?CODEX ++ "SKILL.md")),
    put(Root, ?CODEX ++ "SKILL.md", Original),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, remove, codex, false)),
    ?assertEqual([{?CODEX ++ "my-skill-backup.md", ~"my edits\n"}], snapshot(Root))
end).

unowned_collision_prevents_all_mutation_test() -> with_fixture(fun(Bundle, Root) ->
    %% Even an empty pre-existing skill folder is not ours to claim.
    ok = filelib:ensure_dir(filename:join(Root, ?CLAUDE ++ "placeholder")),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, install, both, false)),
    ?assertNot(filelib:is_dir(filename:join(Root, ".agents"))),
    install(Bundle, Root, codex),
    put(Root, ?CODEX ++ "new.md", ~"user-owned file\n"),
    put(Bundle, "priv/skills/zev-app/new.md", ~"new bundled file\n"),
    put(Bundle, "priv/skills/zev-app/SKILL.md", ~"next guide\n"),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, update, codex, false)),
    ?assertEqual(Before, snapshot(Root))
end).

missing_target_and_no_installed_targets_test() -> with_fixture(fun(Bundle, Root) ->
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, update, installed, false)),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, remove, installed, false)),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, update, codex, false)),
    ?assertEqual([], snapshot(Root)),
    install(Bundle, Root, codex),
    Before = snapshot(Root),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, update, both, false)),
    ?assertEqual(Before, snapshot(Root)),
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, remove, claude, false)),
    ?assertEqual(Before, snapshot(Root))
end).

symlink_safety_test() -> with_fixture(fun(Bundle, Root) ->
    Outside = filename:join(filename:dirname(Root), "outside"),
    ok = file:make_dir(Outside),
    ok = file:make_symlink(Outside, filename:join(Root, ".claude")),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, install, both, false)),
    ?assertNot(filelib:is_dir(filename:join(Root, ".agents"))),
    ?assertEqual([], snapshot(Outside)),
    ok = file:delete(filename:join(Root, ".claude")),
    install(Bundle, Root, codex),
    Original = read(Root, ?CODEX ++ "SKILL.md"),
    put(Outside, "guide.md", Original),
    ok = file:delete(filename:join(Root, ?CODEX ++ "SKILL.md")),
    ok = file:make_symlink(filename:join(Outside, "guide.md"), filename:join(Root, ?CODEX ++ "SKILL.md")),
    [begin
        ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, Action, codex, false)),
        ?assertEqual(Original, read(Outside, "guide.md"))
    end || Action <- [install, update, remove]]
end).

invalid_manifest_test() -> with_fixture(fun(Bundle, Root) ->
    install(Bundle, Root, codex),
    Original = read(Root, ?CODEX ++ ?MANIFEST),
    [begin
        put(Root, ?CODEX ++ ?MANIFEST, Invalid),
        Before = snapshot(Root),
        ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, remove, codex, false)),
        ?assertEqual(Before, snapshot(Root))
    end || Invalid <- [~"erlang:halt().\n", <<Original/binary, "extra\n">>,
        binary:replace(Original, ~"U0tJTEwubWQ=", ~"Li4vZXNjYXBl")]],
    %% A manifest symlink must also be rejected before reading it.
    ok = file:delete(filename:join(Root, ?CODEX ++ ?MANIFEST)),
    put(Root, "manifest-copy", Original),
    ok = file:make_symlink(filename:join(Root, "manifest-copy"), filename:join(Root, ?CODEX ++ ?MANIFEST)),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, remove, codex, false))
end).

%% The version becomes one line of the manifest; a line break would split it.
bundle_version_ending_in_a_newline_test() -> with_fixture(fun(Bundle, _) ->
    put(Bundle, "src/zev_cli.app.src", ~B"""
        {application, zev_cli, [{vsn, "0.2.0\n"}]}.

        """),
    ?assertThrow({cli_error, "Invalid CLI bundle version."}, zev_cli_skills:new(Bundle, codex))
end).

%% A manifest is split into lines before these checks, so no line reaches them
%% with a newline today. They are called directly to keep that from mattering.
manifest_version_ending_in_a_newline_test() ->
    ?assert(zev_cli_skills:valid_version(~"0.2.0-rc.1+build")),
    ?assertNot(zev_cli_skills:valid_version(~"0.2.0\n")).

manifest_hash_ending_in_a_newline_test() ->
    Hash = binary:copy(~"0a", 32),
    ?assertEqual(ok, zev_cli_skills:valid_hash(Hash)),
    ?assertThrow({cli_error, _}, zev_cli_skills:valid_hash(<<Hash/binary, "\n">>)).

bundle_symlink_rejected_test() -> with_fixture(fun(Bundle, Root) ->
    Outside = filename:join(filename:dirname(Root), "bundle-outside"),
    ok = file:make_dir(Outside),
    put(Outside, "secret", ~"must not copy\n"),
    ok = file:make_symlink(Outside, filename:join(Bundle, "priv/skills/zev-app/linked")),
    BundleLink = filename:join(filename:dirname(Root), "current"),
    ok = file:make_symlink(Bundle, BundleLink),
    ?assertThrow({cli_error, _}, zev_cli_skills:run(Bundle, Root, install, both, false)),
    ?assertThrow({cli_error, _}, zev_cli_skills:new(BundleLink, both)),
    ?assertEqual([], snapshot(Root))
end).

trusted_bundle_root_symlink_test() -> with_fixture(fun(Bundle, Root) ->
    BundleLink = filename:join(filename:dirname(Root), "current"),
    ok = file:make_symlink(Bundle, BundleLink),
    ?assertEqual(zev_cli_skills:new(Bundle, both), zev_cli_skills:new(BundleLink, both)),
    install(BundleLink, Root, both),
    ?assertEqual(~"initial guidance\n", read(Root, ?CODEX ++ "SKILL.md")),
    ?assertEqual(~"initial guidance\n", read(Root, ?CLAUDE ++ "SKILL.md")),
    %% Accepting the package link does not accept symlinks inside the package.
    Skills = filename:join(Bundle, "priv/skills"),
    Moved = filename:join(Bundle, "actual-skills"),
    ok = file:rename(Skills, Moved),
    ok = file:make_symlink(Moved, Skills),
    ?assertThrow({cli_error, _}, zev_cli_skills:new(BundleLink, both))
end).

file_delete_preflight_and_rollback_test() -> with_fixture(fun(_, Root) ->
    put(Root, "owned", ~"unchanged\n"),
    ok = file:change_mode(filename:join(Root, "owned"), 8#640),
    Plan = [{delete, "owned", ~"unchanged\n", undefined}],
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(~"unchanged\n", read(Root, "owned")),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root,
        Plan ++ [{create, "owned", ~"collision", 8#644}], existing, false)),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root,
        Plan ++ [{create, "invalid-data", not_iodata, 8#644}], existing, false)),
    ?assertEqual(~"unchanged\n", read(Root, "owned")),
    {ok, Info} = file:read_file_info(filename:join(Root, "owned")),
    ?assertEqual(8#640, Info#file_info.mode band 8#777),
    put(Root, "owned", ~"edited\n"),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(~"edited\n", read(Root, "owned")),
    ok = zev_cli_files:apply(Root, [{delete, "owned", ~"edited\n", undefined}], existing, false),
    ?assertNot(filelib:is_file(filename:join(Root, "owned")))
end).

install(Bundle, Root, Selection) ->
    ?assertEqual(0, zev_cli_skills:run(Bundle, Root, install, Selection, false)).

skill_error(Fun) ->
    try Fun(), error(expected_skill_error)
    catch throw:{cli_error, Message} -> iolist_to_binary(Message) end.

with_fixture(Fun) ->
    %% macOS links /tmp to /private/tmp, and the installer refuses linked paths.
    Temporary = case filelib:is_dir("/private/tmp") of true -> "/private/tmp"; false -> "/tmp" end,
    Base = filename:join(Temporary, "zev-skills-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Bundle = filename:join(Base, "bundle"),
    Root = filename:join(Base, "project"),
    ok = filelib:ensure_dir(filename:join(Root, "placeholder")),
    put(Bundle, "src/zev_cli.app.src", ~"{application, zev_cli, [{vsn, \"0.2.0\"}]}.\n"),
    put(Bundle, "priv/skills/zev-app/SKILL.md", ~"initial guidance\n"),
    put(Bundle, "priv/skills/zev-app/references/old.md", ~"old reference\n"),
    try Fun(Bundle, Root) after file:del_dir_r(Base) end.

put(Root, Path, Data) ->
    Full = filename:join(Root, Path),
    ok = filelib:ensure_dir(Full),
    ok = file:write_file(Full, Data).
read(Root, Path) -> zev_cli_files:read(filename:join(Root, Path)).
snapshot(Root) -> snapshot(Root, "").
snapshot(Root, Rel) ->
    {ok, Names} = file:list_dir(filename:join(Root, Rel)),
    lists:sort(lists:append([begin
        Child = case Rel of "" -> Name; _ -> Rel ++ "/" ++ Name end,
        Full = filename:join(Root, Child),
        case file:read_link_info(Full) of
            {ok, #file_info{type = directory}} -> snapshot(Root, Child);
            {ok, #file_info{type = symlink}} -> {ok, Link} = file:read_link(Full), [{Child, {symlink, Link}}];
            {ok, #file_info{type = regular}} -> [{Child, read(Root, Child)}]
        end
    end || Name <- Names])).
