%% Project-local guidance comes from this CLI bundle. The manifest is data:
%% fixed text fields and file digests, never Erlang terms or application code.
-module(zev_cli_skills).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([new/2, run/5, valid_version/1, valid_hash/1]).

-define(MANIFEST, ".zev-skill-manifest").

new(_, none) -> [];
new(Bundle, Selection) ->
    {Files, Manifest} = bundle(Bundle),
    lists:append([create_plan(Target, Files, Manifest) || Target <- targets(Selection)]).

run(Bundle, Root, Action, Selection, DryRun) ->
    Targets = case Selection of
        installed -> [T || T <- targets(both), installed(Root, T)];
        _ -> targets(Selection)
    end,
    Source = case Action of remove -> undefined; _ -> bundle(Bundle) end,
    Plan = lists:append([plan(Root, T, Action, Source) || T <- Targets]),
    case Plan of
        [] -> io:format("No skill changes; nothing to ~s.~n", [Action]);
        _ ->
            try zev_cli_files:apply(Root, Plan, existing, DryRun)
            catch Class:Reason:Stack ->
                case {Action, DryRun} of
                    {install, false} -> cleanup_install(Root, Targets, Plan);
                    _ -> ok
                end,
                erlang:raise(Class, Reason, Stack)
            end
    end,
    case DryRun of
        false -> lists:foreach(fun(T) -> prune(Root, T, Plan) end, Targets);
        true -> ok
    end,
    0.

targets(codex) -> [".agents/skills/zev-app"];
targets(claude) -> [".claude/skills/zev-app"];
targets(both) -> targets(codex) ++ targets(claude).

bundle(Bundle) ->
    Source = filename:join(Bundle, "priv/skills/zev-app"),
    %% The trusted package root may be a link such as an installation's
    %% `current` directory. Guidance directories inside it must be real dirs.
    lists:foreach(fun(Rel) -> directory(filename:join(Bundle, Rel)) end,
        ["priv", "priv/skills", "priv/skills/zev-app"]),
    Files = lists:sort(source_files(Source, "")),
    case lists:keymember("SKILL.md", 1, Files) of
        true -> ok;
        false -> fail("The CLI bundle is missing zev-app/SKILL.md.")
    end,
    Hashes = [{Path, digest(Data)} || {Path, Data} <- Files],
    Fingerprint = digest(iolist_to_binary([entry(Path, Hash) || {Path, Hash} <- Hashes])),
    Version = bundle_version(Bundle),
    Manifest = iolist_to_binary(["zev-skill-v1\ncli\t", Version,
        "\nbundle\t", Fingerprint, "\n", [entry(Path, Hash) || {Path, Hash} <- Hashes]]),
    {Files, Manifest}.

bundle_version(Bundle) ->
    %% This is the trusted CLI package's app descriptor, not project config.
    Path = filename:join(Bundle, "src/zev_cli.app.src"),
    case file:consult(Path) of
        {ok, [{application, zev_cli, Props}]} ->
            case proplists:get_value(vsn, Props) of
                Version when is_list(Version) ->
                    case valid_version(Version) of
                        true -> Version;
                        false -> fail("Invalid CLI bundle version.")
                    end;
                _ -> fail("Missing CLI bundle version.")
            end;
        _ -> fail("Cannot read the CLI bundle version.")
    end.

source_files(Source, Rel) ->
    Path = case Rel of "" -> Source; _ -> filename:join(Source, Rel) end,
    {ok, Names} = file:list_dir(Path),
    lists:append([begin
        Child = case Rel of "" -> Name; _ -> Rel ++ "/" ++ Name end,
        valid_path(Child),
        case Child =:= ?MANIFEST of
            true -> fail("The bundled skill must not contain an installation manifest.");
            false -> ok
        end,
        Full = filename:join(Source, Child),
        case file:read_link_info(Full) of
            {ok, #file_info{type = directory}} -> source_files(Source, Child);
            {ok, #file_info{type = regular}} -> [{Child, zev_cli_files:read(Full)}];
            _ -> fail(["Unsafe file in CLI skill bundle: ", Full])
        end
    end || Name <- Names]).

entry(Path, Hash) -> ["file\t", Hash, "\t", base64:encode(unicode:characters_to_binary(Path)), "\n"].
digest(Data) -> binary:encode_hex(crypto:hash(sha256, Data), lowercase).

create_plan(Target, Files, Manifest) ->
    [{create, filename:join(Target, Path), Data, 8#644} || {Path, Data} <- Files] ++
        [{create, filename:join(Target, ?MANIFEST), Manifest, 8#644}].

installed(Root, Target) ->
    safe_parents(Root, Target),
    case file:read_link_info(filename:join(Root, Target)) of
        {error, enoent} -> false;
        {ok, #file_info{type = directory}} ->
            case file:read_link_info(filename:join([Root, Target, ?MANIFEST])) of
                {error, enoent} -> false;
                _ -> true
            end;
        _ -> fail(["Expected a skill directory, not a symlink: ", Target])
    end.

plan(Root, Target, Action, Source) ->
    case installed(Root, Target) of
        false when Action =:= install ->
            absent_target(Root, Target),
            {Files, Manifest} = Source,
            create_plan(Target, Files, Manifest);
        false when Action =:= update ->
            fail(["Skill is not installed: ", Target, ". Use zev skills install first."]);
        false -> [];
        true ->
            {OldManifest, Owned} = owned(Root, Target),
            case Action of
                remove -> [{delete, filename:join(Target, Path), Data, undefined} || {Path, Data} <- Owned] ++
                    [{delete, filename:join(Target, ?MANIFEST), OldManifest, undefined}];
                install ->
                    {_, Manifest} = Source,
                    case Manifest =:= OldManifest of
                        true -> [];
                        false -> fail(["Skill was installed from another CLI bundle: ", Target,
                            ". Use zev skills update."])
                    end;
                update -> update_plan(Target, OldManifest, Owned, Source)
            end
    end.

update_plan(Target, OldManifest, Owned, {Files, Manifest}) ->
    CreatesAndReplaces = lists:flatmap(fun({Path, Data}) ->
        Rel = filename:join(Target, Path),
        case lists:keyfind(Path, 1, Owned) of
            false -> [{create, Rel, Data, 8#644}];
            {_, Data} -> [];
            {_, Old} -> [{replace, Rel, Old, Data}]
        end
    end, Files),
    Deletes = [{delete, filename:join(Target, Path), Data, undefined} || {Path, Data} <- Owned,
        not lists:keymember(Path, 1, Files)],
    Meta = case Manifest =:= OldManifest of
        true -> [];
        false -> [{replace, filename:join(Target, ?MANIFEST), OldManifest, Manifest}]
    end,
    CreatesAndReplaces ++ Deletes ++ Meta.

owned(Root, Target) ->
    ManifestPath = filename:join([Root, Target, ?MANIFEST]),
    regular(ManifestPath),
    Manifest = zev_cli_files:read(ManifestPath),
    Hashes = parse_manifest(Manifest),
    Owned = [begin
        Rel = filename:join(Target, Path),
        safe_parents(Root, Rel),
        Full = filename:join(Root, Rel),
        regular(Full),
        Data = zev_cli_files:read(Full),
        case digest(Data) =:= Hash of
            true -> {Path, Data};
            false -> fail(["Skill file was edited: ", Rel,
                ". Back up your edits, restore the original installed bytes from a backup or the CLI bundle used to install it, then retry."])
        end
    end || {Path, Hash} <- Hashes],
    {Manifest, Owned}.

parse_manifest(Data) ->
    case binary:split(Data, ~"\n", [global]) of
        [~"zev-skill-v1", <<"cli\t", Version/binary>>, <<"bundle\t", Bundle/binary>> | Lines]
                when byte_size(Version) > 0 ->
            valid_hash(Bundle),
            case valid_version(Version) of
                true -> ok;
                false -> invalid_manifest()
            end,
            case lists:reverse(Lines) of
                [<<>> | RevEntries] ->
                    Entries = [parse_entry(Line) || Line <- lists:reverse(RevEntries)],
                    Paths = [P || {P, _} <- Entries],
                    case length(Paths) =:= length(lists:usort(Paths)) andalso
                            lists:member("SKILL.md", Paths) andalso
                            digest(iolist_to_binary([entry(P, H) || {P, H} <- Entries])) =:= Bundle of
                        true -> Entries;
                        false -> invalid_manifest()
                    end;
                _ -> invalid_manifest()
            end;
        _ -> invalid_manifest()
    end.

parse_entry(Line) ->
    case binary:split(Line, ~"\t", [global]) of
        [~"file", Hash, Encoded] ->
            valid_hash(Hash),
            Decoded = try base64:decode(Encoded) catch _:_ -> invalid_manifest() end,
            Path = case unicode:characters_to_list(Decoded) of
                Text when is_list(Text) -> Text;
                _ -> invalid_manifest()
            end,
            valid_path(Path),
            case Path =:= ?MANIFEST of true -> invalid_manifest(); false -> {Path, Hash} end;
        _ -> invalid_manifest()
    end.

%% The version is one manifest line, so it must not carry a line break.
-doc false.
valid_version(Version) ->
    re:run(Version, ~S"^[a-zA-Z0-9.+-]+\z", [{capture, none}]) =:= match.

-doc false.
valid_hash(Hash) ->
    case re:run(Hash, ~S"^[0-9a-f]{64}\z", [{capture, none}]) of
        match -> ok;
        _ -> invalid_manifest()
    end.

valid_path(Path) ->
    Parts = string:split(Path, "/", all),
    case Path =/= "" andalso filename:pathtype(Path) =:= relative andalso
        not lists:any(fun(P) -> P =:= "" orelse P =:= "." orelse P =:= ".." end, Parts) andalso
        not lists:any(fun(C) -> C =:= $\\ orelse C < 32 orelse C =:= 127 end, Path) of
        true -> ok;
        false -> fail("Unsafe path in skill bundle or manifest.")
    end.

absent_target(Root, Target) ->
    case file:read_link_info(filename:join(Root, Target)) of
        {error, enoent} -> ok;
        _ -> fail(["Unmanaged skill directory already exists; nothing overwritten: ", Target])
    end.

safe_parents(Root, Rel) ->
    directory(Root),
    lists:foldl(fun(Part, Parent) ->
        Path = filename:join(Parent, Part),
        case file:read_link_info(Path) of
            {error, enoent} -> ok;
            {ok, #file_info{type = directory}} -> ok;
            _ -> fail(["Refusing to access a non-directory or symlink: ", Path])
        end,
        Path
    end, Root, lists:droplast(filename:split(Rel))),
    ok.

directory(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = directory}} -> ok;
        _ -> fail(["Expected a directory, not a symlink: ", Path])
    end.
regular(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular}} -> ok;
        {error, enoent} -> fail(["Skill installation file is missing: ", Path,
            ". Restore the original installed bytes from a backup or the CLI bundle used to install it, then retry."]);
        _ -> fail(["Expected an unchanged regular skill file, not a symlink: ", Path])
    end.

%% A failed install rolls back its files. Remove only empty directories inside
%% targets that were absent before that install, so retry can claim them again.
cleanup_install(Root, Targets, Plan) ->
    Created = [Rel || {create, Rel, _, _} <- Plan],
    NewTargets = [T || T <- Targets, lists:member(filename:join(T, ?MANIFEST), Created)],
    lists:foreach(fun(Target) ->
        prune_files(Root, Target, [Rel || Rel <- Created, lists:prefix(Target ++ "/", Rel)])
    end, NewTargets).

%% Only remove empty directories that held managed files, up to the skill root.
%% Custom files keep their directory (and the containing skill directory) alive.
prune(Root, Target, Plan) ->
    Deleted = [Rel || {delete, Rel, _, _} <- Plan, lists:prefix(Target ++ "/", Rel)],
    prune_files(Root, Target, Deleted).

prune_files(Root, Target, Files) ->
    Dirs = lists:usort(lists:append([parent_dirs(filename:dirname(Rel), Target) || Rel <- Files])),
    lists:foreach(fun(Dir) ->
        try safe_parents(Root, Dir) of
            ok -> file:del_dir(filename:join(Root, Dir));
            _ -> ok
        catch
            _:_ -> ok
        end
    end, lists:reverse(lists:sort(Dirs))).
parent_dirs(Target, Target) -> [Target];
parent_dirs(Dir, Target) -> [Dir | parent_dirs(filename:dirname(Dir), Target)].

invalid_manifest() -> fail("Invalid skill installation manifest; nothing changed.").
fail(Message) -> throw({cli_error, Message}).
