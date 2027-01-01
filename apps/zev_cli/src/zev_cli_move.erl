%% Move an app from Git dependencies to package versions, in one reversible step.
%% Run from the installed CLI: a Git app's pinned CLI predates this command.
-module(zev_cli_move).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([run/4, plan/5]).

run(#{root := Root, build_root := BuildRoot}, Bundle, Options, Rebar) ->
    try
        zev_cli_upgrade:marker_check(Root, BuildRoot),
        #{config := Config, deps := Deps} = zev_cli_upgrade:checked(zev_cli_deps:inspect_setup(Root, #{})),
        zev_cli_upgrade:checkout_check(Root),
        case maps:get(url, hd(Deps)) of
            registry ->
                io:put_chars("This app already uses package versions. Run zev upgrade to update them.\n"), 0;
            _ ->
                Entry = zev_cli_files:read(filename:join(Bundle, "priv/templates/registry.config.tpl")),
                %% Refusals decided by the app's own files come before the first request.
                Addition = addition(Config, Entry),
                _ = launchers(Root),
                Repository = repository(Config, Entry),
                Target = zev_cli_upgrade:select(published(Repository, Deps),
                    [Tag || #{revision := {tag, Tag}} <- Deps], maps:get(target, Options, undefined)),
                {Original, Planned} = plan(Root, Bundle, Deps, Target, Addition),
                show(Deps, Target, Original, Planned),
                case maps:get(dry_run, Options, false) of
                    true -> io:put_chars("Dry run: no files written and no rebar3 commands run.\n"), 0;
                    false -> zev_cli_upgrade:apply_upgrade(Root, Original, Planned, Deps, Target, Rebar)
                end
        end
    catch throw:{cli_error, Message} -> io:format(standard_error, "zev registry: ~ts~n", [Message]), 1 end.

%% The app may already name this repository, for example after a partial manual move.
repository(Config, Entry) ->
    case zev_cli_registry:configured(Config) of true -> Config; false -> terms(Entry) end.
addition(Config, Entry) ->
    case {zev_cli_registry:configured(Config), proplists:is_defined(hex, Config)} of
        {true, _} -> [];
        {false, false} -> ["\n", Entry];
        {false, true} -> fail(["rebar.config already has a hex entry. Add this repository to its repos list, then retry:\n", Entry])
    end.

%% A version works only when every package the app uses was published with it.
published(Repository, Deps) ->
    Found = [{Name, zev_cli_registry:tags(Repository, Name)} || #{name := Name} <- Deps],
    case [atom_to_list(Name) || {Name, []} <- Found] of
        [] -> ok;
        Missing -> fail(["These packages are not in the registry: ", lists:join(", ", Missing),
            ". They may be renamed or unreleased. Update or remove them in rebar.config, then retry."])
    end,
    [{_, First} | Rest] = Found,
    case [Tag || Tag <- First, lists:all(fun({_, Tags}) -> lists:member(Tag, Tags) end, Rest)] of
        [] -> fail("No single release contains every Ze'ev package this app uses. Check the release notes for renamed packages.");
        Tags -> Tags
    end.

-doc false.
plan(Root, Bundle, Deps, Target, Addition) ->
    Launchers = [{Path, zev_cli_files:read(filename:join(Bundle, Source))} || {Path, Source} <- launchers(Root)],
    Original = zev_cli_upgrade:snapshot(Root, [Path || {Path, _} <- Launchers]),
    Rewritten = zev_cli_upgrade:replace(Original, Deps, fun(#{name := Name}) ->
        {Name, Requirement} = zev_cli_deps:dependency(Name, registry, {tag, Target}),
        io_lib:format("{~p, ~tp}", [Name, Requirement]) end),
    #{"rebar.config" := Base} = Rewritten,
    Planned = maps:merge(Rewritten#{"rebar.config" => iolist_to_binary([Base, Addition])},
        maps:from_list(Launchers)),
    #{deps := After} = zev_cli_upgrade:checked(zev_cli_deps:inspect(Root, Planned)),
    case [{N, U, T} || #{name := N, url := U, tag := T} <- After] =:=
            [{N, registry, Target} || #{name := N} <- Deps] of
        true -> {Original, Planned};
        false -> fail("The config script computes or overrides Ze'ev dependencies dynamically. Use literal dependencies before moving.")
    end.

%% Only the launchers the app already has are replaced.
launchers(Root) ->
    [Launcher || {Path, _} = Launcher <- [
        {"bin/zev.escript", "priv/bin/zev.escript"},
        {"bin/tailwind", "priv/templates/tailwind.escript.tpl"}],
        kind(Root, "bin") =:= directory, kind(Root, Path) =:= regular].

%% Like the generators, never write through a link: its target may be a file
%% outside the app, which the printed plan would not name.
kind(Root, Path) ->
    case file:read_link_info(filename:join(Root, Path)) of
        {ok, #file_info{type = symlink}} ->
            fail([Path, " is a symbolic link. zev registry replaces the app's launchers and does not write "
                "through links. Replace the link with a copy of its target, then retry."]);
        {ok, #file_info{type = Type}} -> Type;
        {error, _} -> missing
    end.

show(Deps, Target, Original, Planned) ->
    "v" ++ Version = Target,
    io:format("Move every direct Ze'ev dependency to version ~s~n", [Version]),
    [io:format("  ~p: ~s -> ~s~n", [Name, Revision, Version]) || #{name := Name, revision := {_, Revision}} <- Deps],
    [io:format("  Update ~s~n", [Path]) || Path <- lists:sort(maps:keys(Original)),
        maps:get(Path, Original) =/= maps:get(Path, Planned)],
    io:format("  Release notes: https://github.com/hegyessy/zev/releases/tag/~s~n", [Target]).

terms(Data) ->
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Data)),
    {ok, Term} = erl_parse:parse_term(Tokens),
    [Term].
fail(Message) -> throw({cli_error, lists:flatten([case M of _ when is_binary(M) -> binary_to_list(M); _ -> M end || M <- Message])}).
