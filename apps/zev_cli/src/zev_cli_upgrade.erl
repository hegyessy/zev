%% Coordinated upgrades edit only literal Ze'ev version tokens, never pretty-print
%% a user's configuration. All discovery and validation precede the first write.
-module(zev_cli_upgrade).
-moduledoc false.
-compile(warn_missing_doc).
-export([run/3, rewrite/3, replace/3, select/3, marker_check/2, checkout_check/1,
    snapshot/2, checked/1, apply_upgrade/6, remote_tags/3]).

run(#{root := Root, build_root := BuildRoot}, Options, Rebar) ->
    try
        marker_check(Root, BuildRoot),
        Original = snapshot(Root, []),
        #{config := Config, deps := Deps} = checked(zev_cli_deps:inspect(Root)),
        checkout_check(Root),
        Url = maps:get(url, hd(Deps)),
        Tags = case Url of
            registry -> zev_cli_registry:tags(Config);
            %% The registry lookup on the other branch has the same deadline.
            _ -> remote_tags(Root, Url, 15000)
        end,
        Target = select(Tags, [maps:get(tag, D) || D <- Deps], maps:get(target, Options, undefined)),
        case lists:all(fun(D) -> maps:get(tag, D) =:= Target end, Deps) of
            true -> io:format("Every Ze'ev pin already names ~s. Nothing changed.~n", [Target]), 0;
            false ->
                Planned = rewrite(Original, Deps, Target),
                #{deps := After} = checked(zev_cli_deps:inspect(Root, Planned)),
                Expected = [D#{tag => Target, term => replace_term(maps:get(term, D), Target)} || D <- Deps],
                case After =:= Expected of
                    true -> ok;
                    false -> fail("The config script computes or overrides Ze'ev dependencies dynamically. Use literal pins before upgrading.")
                end,
                show_plan(Deps, Target, Original, Planned),
                case maps:get(dry_run, Options, false) of
                    true -> io:format("Dry run: no files written and no rebar3 commands run.~n"), 0;
                    false -> apply_upgrade(Root, Original, Planned, Deps, Target, Rebar)
                end
        end
    catch throw:{cli_error, Message} -> io:format(standard_error, "zev upgrade: ~ts~n", [Message]), 1 end.

marker_check(Root, BuildRoot) ->
    {ok, Marker} = file:read_file(filename:join(Root, ".zev")),
    case Root =/= BuildRoot orelse re:run(Marker, ~S"(?m)^build_root=", []) =/= nomatch of
        true -> fail(".zev build_root builds from a framework checkout. Update the checkout with Git instead.");
        false -> ok
    end,
    Base = case file:consult(filename:join(Root, "rebar.config")) of
        {ok, Terms} -> Terms;
        {error, _} -> fail("Cannot parse rebar.config. Fix its Erlang terms before upgrading.")
    end,
    case proplists:is_defined(project_app_dirs, Base) of
        true -> fail("project_app_dirs builds from a framework checkout. Update the checkout with Git instead.");
        false -> ok
    end.
checkout_check(Root) ->
    Overrides = [filename:basename(P) || P <- filelib:wildcard(filename:join([Root, "_checkouts", "*"])),
        filename:basename(P) =:= "zev" orelse lists:prefix("zev_", filename:basename(P))],
    case Overrides of [] -> ok; _ -> fail(io_lib:format(
        "Local _checkouts override Ze'ev dependencies: ~s. Remove those overrides or update them with Git.",
        [string:join(Overrides, ", ")])) end.
snapshot(Root, Extra) ->
    maps:from_list([{Name, original(Root, Name)}
        || Name <- ["rebar.config", "rebar.config.script", "rebar.lock" | Extra]]).

original(Root, Name) ->
    _ = zev_cli_files:regular_or_missing(Root, Name),
    case file:read_file(filename:join(Root, Name)) of
        {ok, Data} -> Data;
        {error, enoent} -> missing;
        {error, Why} -> fail(io_lib:format("Cannot read ~s: ~p", [Name, Why]))
    end.
checked({ok, Value}) -> Value;
checked({error, Message}) -> fail(Message).

select(Tags, Current, Explicit) ->
    Parsed = [{T, V} || T <- lists:usort(Tags), {ok, V} <- [zev_cli_deps:semver(T)]],
    CurrentVs = [begin {ok, V} = zev_cli_deps:semver(T), V end || T <- Current],
    Target = case Explicit of
        undefined ->
            AllowPre = lists:any(fun({_, _, _, P}) -> P =/= [] end, CurrentVs),
            Eligible = [{T, V} || {T, V = {_, _, _, P}} <- Parsed, AllowPre orelse P =:= []],
            case lists:sort(fun({_, A}, {_, B}) -> zev_cli_deps:compare(A, B) =:= lt end, Eligible) of
                [] -> fail("No eligible release tags found. Check repository access or choose an explicit prerelease version.");
                Sorted -> element(1, lists:last(Sorted))
            end;
        _ ->
            T = case Explicit of "v" ++ _ -> Explicit; _ -> "v" ++ Explicit end,
            case lists:keymember(T, 1, Parsed) of
                true -> T;
                false -> fail(io_lib:format("Release ~s is not published. Choose a published vMAJOR.MINOR.PATCH[-PRE] release.", [T]))
            end
    end,
    {ok, TargetV} = zev_cli_deps:semver(Target),
    case lists:any(fun(V) -> zev_cli_deps:compare(TargetV, V) =:= lt end, CurrentVs) of
        true -> fail("The target is older than a current Ze'ev pin. To go back, restore committed rebar.config, rebar.config.script, and rebar.lock from Git.");
        false -> Target
    end.
-doc false.
remote_tags(Root, Url, Timeout) ->
    Git = case os:find_executable("git") of
        false -> fail("Git is required to list releases. Install Git and retry.");
        Exe -> Exe
    end,
    case zev_cli_deps:git(Git, ["ls-remote", "--tags", "--", Url], Root, Timeout) of
        {ok, Output} -> [binary_to_list(Tag) || Line <- binary:split(Output, ~"\n", [global]),
            [_, <<"refs/tags/", Tag/binary>>] <- [binary:split(Line, ~"\t")],
            zev_cli_deps:semver(Tag) =/= error];
        timeout -> fail(io_lib:format("Listing release tags took longer than ~b seconds and was stopped. "
            "The repository host may be unreachable, or Git may be waiting for an answer, such as an SSH key passphrase, "
            "that zev upgrade never gives. Run git ls-remote --tags locally to see what it waits for.", [Timeout div 1000]));
        credentials -> fail("The configured repository needs credentials that Git could not supply without asking, "
            "and zev upgrade never prompts for them. Sign in first, for example by adding "
            "your SSH key to ssh-agent or setting up a Git credential helper; confirm with git ls-remote --tags, then retry.");
        failed -> fail("Cannot list release tags from the configured repository. Check Git/SSH access to the repository or mirror; run git ls-remote --tags locally to diagnose access errors.")
    end.

%% Match parsed literal dependency tuples, then replace only the string token
%% inside {tag, ...} or a version requirement. Tokens supply byte-accurate source spans, preserving even
%% comments between tokens and UTF-8 text elsewhere in the file.
rewrite(Files, Deps, Target) ->
    edit(Files, Deps, fun tag_span/2, fun(#{term := Term}) -> [$", pin_text(Term, Target), $"] end).
%% Changing the kind of dependency replaces its whole tuple instead.
replace(Files, Deps, Text) -> edit(Files, Deps, fun tuple_span/2, Text).

edit(Files, Deps, Span, Text) ->
    Locations = lists:append([locations(Name, Data, Deps, Span) || Name <- ["rebar.config", "rebar.config.script"],
        Data <- [maps:get(Name, Files, missing)], Data =/= missing]),
    lists:foreach(fun(D) ->
        Matches = [L || L = {_, _, _, Term} <- Locations, Term =:= maps:get(term, D)],
        case Matches of [_] -> ok; _ -> fail(io_lib:format(
            "Cannot uniquely locate the literal pin for ~p in rebar.config or rebar.config.script. Replace dynamic or duplicate definitions with one literal dependency entry.",
            [maps:get(name, D)])) end
    end, Deps),
    lists:foldl(fun({Name, Offset, Length, Term}, Acc) ->
        <<Before:Offset/binary, _:Length/binary, After/binary>> = maps:get(Name, Acc),
        [Dep] = [D || D = #{term := T} <- Deps, T =:= Term],
        Acc#{Name => iolist_to_binary([Before, Text(Dep), After])}
    end, Files, lists:reverse(lists:sort(Locations))).
locations(Name, Data, Deps, Span) ->
    case erl_scan:string(unicode:characters_to_list(Data), {1, 1}, [text]) of
        {ok, Tokens, _} -> literal_locations(Tokens, Name, Data, [maps:get(term, D) || D <- Deps], Span);
        _ -> fail(io_lib:format("Cannot scan ~s. Fix the configuration syntax first.", [Name]))
    end.
literal_locations([], _, _, _, _) -> [];
literal_locations([{'{', _} | _] = Tokens, Name, Data, Terms, Span) ->
    Found = case tuple_tokens(Tokens, 0, []) of
        {ok, Tuple} -> case erl_parse:parse_term(Tuple ++ [{dot, 0}]) of
            {ok, Term} -> case lists:member(Term, Terms) of
                true -> {Offset, Length} = Span(Tuple, Data), [{Name, Offset, Length, Term}];
                false -> []
            end;
            _ -> []
        end;
        error -> []
    end,
    Found ++ literal_locations(tl(Tokens), Name, Data, Terms, Span);
literal_locations([_ | Rest], Name, Data, Terms, Span) -> literal_locations(Rest, Name, Data, Terms, Span).
pin_text({_, "~> " ++ _}, "v" ++ Version) -> "~> " ++ Version;
pin_text(_, Tag) -> Tag.
tuple_tokens([], _, _) -> error;
tuple_tokens([{'}', _} = T | _], 1, Acc) -> {ok, lists:reverse([T | Acc])};
tuple_tokens([{'{', _} = T | Ts], N, Acc) -> tuple_tokens(Ts, N + 1, [T | Acc]);
tuple_tokens([{'}', _} = T | Ts], N, Acc) -> tuple_tokens(Ts, N - 1, [T | Acc]);
tuple_tokens([T | Ts], N, Acc) -> tuple_tokens(Ts, N, [T | Acc]).
tag_span([{'{', _}, {atom, _, _}, {',', _}, {string, Anno, _}, {'}', _}], Data) ->
    string_span(Anno, Data);
tag_span([{'{', _}, {atom, _, tag}, {',', _}, {string, Anno, _}, {'}', _} | _], Data) ->
    string_span(Anno, Data);
tag_span([{'{', _}, {atom, _, tag}, {',', _}, {sigil_prefix, _, Kind},
        {string, Anno, _}, {sigil_suffix, _, []}, {'}', _} | _], Data)
        when Kind =:= 'S'; Kind =:= 's' ->
    string_span(Anno, Data);
tag_span([_ | Ts], Data) -> tag_span(Ts, Data);
tag_span([], _) -> fail("Cannot edit this version spelling. Use one quoted string per Ze'ev version or release tag.").
tuple_span(Tuple, Data) ->
    {Start, _} = string_span(element(2, hd(Tuple)), Data),
    {End, Length} = string_span(element(2, lists:last(Tuple)), Data),
    {Start, End + Length - Start}.
string_span(Anno, Data) ->
    {Line, Column} = erl_anno:location(Anno),
    Lines = binary:split(Data, ~"\n", [global]),
    Previous = lists:sublist(Lines, Line - 1),
    Prefix = unicode:characters_to_binary(lists:sublist(unicode:characters_to_list(lists:nth(Line, Lines)), Column - 1)),
    Offset = lists:sum([byte_size(L) + 1 || L <- Previous]) + byte_size(Prefix),
    {Offset, byte_size(unicode:characters_to_binary(erl_anno:text(Anno)))}.
replace_term({Name, "~> " ++ _} = Term, T) -> {Name, pin_text(Term, T)};
replace_term({Name, {git_subdir, Url, _, Sub}}, T) -> {Name, {git_subdir, Url, {tag, T}, Sub}};
replace_term({Name, Vsn, Source}, T) -> {Name, Vsn, element(2, replace_term({Name, Source}, T))}.
show_plan(Deps, Target, Original, Planned) ->
    io:format("Upgrade every direct Ze'ev dependency to ~s~n", [Target]),
    [io:format("  ~p: ~s -> ~s~n", [maps:get(name, D), maps:get(tag, D), Target]) || D <- Deps],
    [io:format("  Update ~s~n", [Name]) || Name <- lists:sort(maps:keys(Original)), maps:get(Name, Original) =/= maps:get(Name, Planned)],
    io:format("  Release notes: https://github.com/hegyessy/zev/releases/tag/~s~n", [Target]).

apply_upgrade(Root, Original, Planned, Deps, Target, Rebar) ->
    Names = string:join([atom_to_list(maps:get(name, D)) || D <- Deps], ","),
    try
        write_changed(Root, Original, Planned),
        #{deps := Actual} = checked(zev_cli_deps:inspect(Root)),
        true = lists:all(fun(D) -> maps:get(tag, D) =:= Target end, Actual),
        io:format("Updating dependencies with rebar3 upgrade ~s...~n", [Names]),
        case Rebar(Root, ["upgrade", Names], []) of
            0 -> ok;
            Code -> fail(io_lib:format("rebar3 upgrade exited with status ~b", [Code]))
        end
    catch
        throw:{cli_error, Message} -> roll_back(Root, Original, string:trim(Message, trailing, "."), Rebar);
        Class:Reason -> roll_back(Root, Original, io_lib:format("unexpected ~p: ~p", [Class, Reason]), Rebar)
    end,
    io:format("Running tests with rebar3 eunit...~n"),
    TestStatus = try Rebar(Root, ["eunit"], []) catch _:_ -> 1 end,
    case TestStatus of
        0 -> io:format("Upgraded to ~s. Review release-note configuration changes; review and commit every changed file, including rebar.lock. Restart bin/zev server; rebuild packaged apps with bin/zev release.~n", [Target]), 0;
        _ ->
            Commands = backup(Root, Original),
            io:format("Dependencies upgraded, but app tests failed. The upgraded files were kept so you can fix the failures.~nTo restore the original files and verify the original build, run from the app directory:~n"),
            [io:format("  ~s~n", [Command]) || Command <- Commands],
            1
    end.

roll_back(Root, Original, Cause, Rebar) ->
    io:format("Dependency update failed: ~ts.~n", [Cause]),
    restore(Root, Original),
    io:format("Original files restored; verifying the original build...~n"),
    Verify = try Rebar(Root, ["eunit"], []) catch _:_ -> 1 end,
    %% rebar3 may have rewritten the lock while verifying.
    restore(Root, Original),
    case Verify of
        0 -> io:format("Original versions build and tests pass.~n");
        _ -> io:format("Original files are restored, but verification failed. Fix the reported build/access error, then run bin/zev test.~n")
    end,
    fail("Upgrade stopped; original dependency files restored.").

%% Put back every file that can be put back. One path that cannot be written
%% must not leave the others upgraded, or hide which ones still are.
restore(Root, Original) ->
    Failed = [{Name, Why} || {Name, Value} <- lists:sort(maps:to_list(Original)),
        {error, Why} <- [write_value(Root, Name, Value)]],
    case Failed of
        [] -> ok;
        _ ->
            Names = [Name || {Name, _} <- Failed],
            io:format("Rollback is incomplete. Restored to the original: ~ts.~nNot restored: ~ts.~n"
                "The app now mixes original and upgraded files. Do not build or commit it until every file is restored.~n",
                [list(lists:sort(maps:keys(Original)) -- Names),
                    list([io_lib:format("~ts (~p)", [Name, Why]) || {Name, Why} <- Failed])]),
            %% The original bytes exist only in this process: keep them.
            try backup(Root, maps:with(Names, Original)) of
                Commands ->
                    io:format("The original content was saved. Clear what blocks each path, then run from the app directory:~n"),
                    [io:format("  ~s~n", [Command]) || Command <- Commands]
            catch _:_ -> io:format("The original content could not be saved either. Restore those files from Git or a backup.~n")
            end,
            fail(["Upgrade stopped with an incomplete rollback. Not restored: ", list(Names), "."])
    end.
list([]) -> "none";
list(Items) -> lists:join(", ", Items).

write_changed(Root, Before, After) ->
    [case write_value(Root, N, V) of
        ok -> ok;
        {error, Why} -> fail(io_lib:format("cannot write ~ts (~p)", [N, Why]))
    end || {N, V} <- lists:sort(maps:to_list(After)), V =/= maps:get(N, Before)], ok.
write_value(Root, Name, Value) ->
    %% A build hook may have replaced a target or parent since snapshot/2.
    try zev_cli_files:regular_or_missing(Root, Name) of
        _ -> write_file_value(filename:join(Root, Name), Value)
    catch throw:{cli_error, _} -> {error, unsafe_path} end.

write_file_value(Path, missing) -> case file:delete(Path) of {error, enoent} -> ok; Result -> Result end;
write_file_value(Path, Data) -> file:write_file(Path, Data).
backup(Root, Original) ->
    Name = ".zev-upgrade-backup-" ++ integer_to_list(erlang:system_time(microsecond)),
    Dir = filename:join(Root, Name), ok = file:make_dir(Dir),
    Commands = [case Data of
        missing -> "rm -f " ++ shell_quote(File);
        _ ->
            Copy = filename:join(Dir, File), ok = filelib:ensure_dir(Copy),
            ok = file:write_file(Copy, Data),
            "cp " ++ shell_quote(Name ++ "/" ++ File) ++ " " ++ shell_quote(File)
    end || {File, Data} <- lists:sort(maps:to_list(Original))],
    Commands ++ ["bin/zev test"].
shell_quote(S) -> "'" ++ lists:flatten(string:replace(S, "'", "'\\''", all)) ++ "'".
fail(Message) -> throw({cli_error, lists:flatten(Message)}).
