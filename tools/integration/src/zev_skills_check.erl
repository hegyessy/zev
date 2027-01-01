-module(zev_skills_check).
-export([check/1]).

%% Exercise packaged bytes and the pinned project launcher, including the exact
%% human documentation commands. No coding-tool account is needed for this check.
check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Skills Test"),
    Bundle = filename:join(Work, "installed"),
    run([zev_tool_registry:source(Root, Env, "scripts/package_cli.sh"), Bundle], Work, Env),
    Source = filename:join(Root, "apps/zev_cli/priv/skills/zev-app"),
    Packaged = filename:join(Bundle, "priv/skills/zev-app"),
    files(Source) =:= files(Packaged) orelse error(packaged_skills_differ),
    [true = filelib:is_file(filename:join(Packaged, Rel)) || Rel <-
        ["references/api-help.md", "references/api-channels.md", "references/forms.md"]],
    links(Packaged),
    Global = filename:join(Bundle, "bin/zev"),
    Linked = filename:join(Work, "current"),
    ok = file:make_symlink(Bundle, Linked),
    run([filename:join(Linked, "bin/zev"), "new", "skills_linked"], Work, Env),
    true = filelib:is_file(filename:join(Work, "skills_linked/.agents/skills/zev-app/SKILL.md")),
    run([Global, "new", "skills_app", "--dry-run"], Work, Env),
    false = filelib:is_dir(filename:join(Work, "skills_app")),
    run([Global, "new", "skills_app"], Work, Env),
    App = filename:join(Work, "skills_app"),
    Codex = ".agents/skills/zev-app/SKILL.md",
    Claude = ".claude/skills/zev-app/SKILL.md",
    Original = read(App, Codex),
    Original = read(App, Claude),
    installed(Packaged, App),
    run([Global, "skills", "install"], filename:join(App, "src"), Env),
    installed(Packaged, App),
    %% A global CLI may contain newer guidance; project commands still delegate.
    write(Bundle, "priv/skills/zev-app/SKILL.md", <<Original/binary, "\nGlobal-only guidance.\n">>),
    run([Global, "skills", "update"], App, Env),
    Original = read(App, Codex),
    Pinned = filename:join(App, "_build/default/lib/zev_cli"),
    installed(filename:join(Pinned, "priv/skills/zev-app"), App),
    Config = read(App, "rebar.config"),
    Lock = read(App, "rebar.lock"),
    Updated = <<Original/binary, "\nPinned package update.\n">>,
    write(Pinned, "priv/skills/zev-app/SKILL.md", Updated),
    run([Global, "skills", "update", "--dry-run"], App, Env),
    Original = read(App, Codex),
    run([Global, "skills", "update"], App, Env),
    Updated = read(App, Codex), Updated = read(App, Claude),
    installed(filename:join(Pinned, "priv/skills/zev-app"), App),
    Config = read(App, "rebar.config"), Lock = read(App, "rebar.lock"),
    %% One edited target prevents writes to the other target too.
    Edited = <<Updated/binary, "\nUser edit.\n">>,
    write(App, Claude, Edited),
    write(Pinned, "priv/skills/zev-app/SKILL.md", Original),
    run([Global, "skills", "update"], App, Env, 1),
    Updated = read(App, Codex), Edited = read(App, Claude),
    run([Global, "skills", "remove"], App, Env, 1),
    Updated = read(App, Codex),
    write(App, Claude, Updated),
    write(App, ".agents/skills/zev-app/custom.md", ~"User guidance\n"),
    write(App, "AGENTS.md", ~"User instructions\n"),
    write(App, "CLAUDE.md", ~"User instructions\n"),
    run([Global, "skills", "remove"], App, Env),
    false = filelib:is_file(filename:join(App, Codex)),
    false = filelib:is_file(filename:join(App, Claude)),
    [false = filelib:is_file(filename:join([App, Target, Rel])) || {Rel, _} <- files(Packaged),
        Target <- [".agents/skills/zev-app", ".claude/skills/zev-app"]],
    ~"User guidance\n" = read(App, ".agents/skills/zev-app/custom.md"),
    ~"User instructions\n" = read(App, "AGENTS.md"),
    ~"User instructions\n" = read(App, "CLAUDE.md"),
    %% An unowned same-name skill is never adopted or overwritten.
    run([Global, "skills", "install"], App, Env, 1),
    false = filelib:is_file(filename:join(App, Claude)),
    selections(Global, Work, Env),
    run([Global, "new", "skills_guide", "--skills", "none"], Work, Env),
    Guide = filename:join(Work, "skills_guide"),
    false = filelib:is_dir(filename:join(Guide, ".agents")),
    false = filelib:is_dir(filename:join(Guide, ".claude")),
    Commands = binary:split(zev_tool_guide:sample(Root, "cli_skills"), ~"\n", [global, trim_all]),
    [begin
        ["bin/zev" | Args] = string:lexemes(binary_to_list(Line), " "),
        run(["bin/zev" | Args], Guide, Env)
    end || Line <- Commands],
    false = filelib:is_file(filename:join(Guide, Codex)),
    false = filelib:is_file(filename:join(Guide, Claude)),
    zev_skills_guidance:check(Global, Work, Env),
    ct:pal("Passed: packaged skill defaults/selections, pinned delegation, previews, repeat install, "
        "version refresh without dependency changes, conflicts, custom-file preservation and canonical commands.")
end).

installed(Source, App) ->
    Expected = files(Source),
    [begin
        Directory = filename:join(App, Target),
        Expected = [{Rel, Bytes} || {Rel, Bytes} <- files(Directory), Rel =/= ".zev-skill-manifest"],
        links(Directory)
    end || Target <- [".agents/skills/zev-app", ".claude/skills/zev-app"]], ok.

files(Directory) ->
    Prefix = length(Directory) + 1,
    lists:sort(filelib:fold_files(Directory, ".*", true,
        fun(Path, Acc) -> [{lists:nthtail(Prefix, Path), zev_tool_files:read(Path)} | Acc] end, [])).

links(Directory) ->
    [begin
        case re:run(Bytes, ~S|\[[^\]]+\]\(([^)#\s]+)(?:#[^)]*)?\)|,
                [global, {capture, [1], list}]) of
            nomatch -> ok;
            {match, Matches} -> [begin
                case uri_string:parse(Link) of
                    #{scheme := _} -> ok;
                    _ ->
                        Path = filename:join([Directory, filename:dirname(Rel), Link]),
                        filelib:is_file(Path) orelse error({missing_skill_reference, Rel, Link})
                end
            end || [Link] <- Matches]
        end
    end || {Rel, Bytes} <- files(Directory), filename:extension(Rel) =:= ".md"], ok.

selections(Global, Work, Env) ->
    lists:foreach(fun({Tool, Other}) ->
        Name = "skills_" ++ Tool,
        run([Global, "new", Name, "--skills", Tool], Work, Env),
        App = filename:join(Work, Name),
        SelectedDir = case Tool of "codex" -> ".agents"; "claude" -> ".claude" end,
        true = filelib:is_file(filename:join([App, SelectedDir, "skills/zev-app/SKILL.md"])),
        false = filelib:is_dir(filename:join(App, Other))
    end, [{"codex", ".claude"}, {"claude", ".agents"}]).

read(Root, Rel) -> zev_tool_files:read(filename:join(Root, Rel)).
write(Root, Rel, Bytes) -> zev_tool_files:write(filename:join(Root, Rel), Bytes).
run(Args, Cwd, Env) -> run(Args, Cwd, Env, 0).
run(Args, Cwd, Env, Expected) ->
    {Status, Output} = zev_tool_process:run(Args, #{cwd => Cwd, env => Env}, 180000),
    case Status of
        Expected -> ct:pal("~ts", [Output]);
        _ -> error({skills_command_failed, Args, Expected, Status, Output})
    end.
