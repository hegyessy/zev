%% Coordinated release pins. Historical files and standalone examples are excluded.
-module(zev_release_metadata).
-export([current_version/1, next_version/1, check/1, plan/2, update/2, tags/2]).

current_version(Root) ->
    [{application, zev, Properties}] = consult(filename:join(Root, "apps/zev/src/zev.app.src")),
    Version = unicode:characters_to_binary(proplists:get_value(vsn, Properties, "")),
    valid_version(Version),
    Version.

%% A disposable successor for upgrade tests, not a release decision.
next_version(Version) ->
    case re:run(Version, <<"\\A(.+[-.])([0-9]+)\\z">>, [{capture, [1, 2], binary}]) of
        {match, [Prefix, Number]} -> <<Prefix/binary, (integer_to_binary(binary_to_integer(Number) + 1))/binary>>;
        nomatch -> <<Version/binary, ".1">>
    end.

check(Root) ->
    Version = current_version(Root),
    Errors = availability_errors(Root) ++ lists:flatmap(fun({Path, Kind, Required}) ->
        Values = values(read(Path), Kind),
        Name = relative(Root, Path),
        Missing = case Required andalso Values =:= [] of
            true -> [io_lib:format("~ts: release field is missing", [Name])];
            false -> []
        end,
        Missing ++ [io_lib:format("~ts: expected ~ts, found ~ts", [Name, Version, V]) ||
            V <- Values, V =/= Version]
    end, targets(Root)),
    case Errors of
        [] -> Version;
        _ -> error({release_metadata, unicode:characters_to_binary(lists:join("\n", Errors))})
    end.

%% Compute every edit before writing anything, rejecting existing drift first.
plan(Root, Version) ->
    valid_version(Version),
    Previous = check(Root),
    lists:foldl(fun({Path, Kind, _}, Changes) ->
        Original = read(Path),
        Updated = case lists:member(Kind, [recipe_pin, availability]) andalso Version =:= Previous of
            true -> Original;
            false -> replace(maps:get(Path, Changes, Original), Kind, Version)
        end,
        case Updated =:= Original of
            true -> Changes;
            false -> Changes#{Path => Updated}
        end
    end, #{}, targets(Root)).

update(Root, Version) ->
    Changes = plan(Root, Version),
    maps:foreach(fun(Path, Bytes) -> ok = file:write_file(Path, Bytes) end, Changes),
    Version = check(Root),
    Changes.

%% Standalone example upgrades are explicit, outside the coordinated plan.
tags(Source, Version) ->
    valid_version(Version),
    #{versions => values(Source, tag), source => replace(Source, tag, Version)}.

valid_version(Version) ->
    Pattern = <<"\\A(?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)"
        "(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?\\z">>,
    case re:run(Version, Pattern, [{capture, none}]) of
        match -> ok;
        nomatch -> error({release_metadata, <<"Expected a version such as 0.1.0-alpha.5 or 0.1.0 (without v)">>})
    end.

pattern(manifest) -> <<"(\\{vsn,\\s*\")([^\"]+)(\"\\})">>;
pattern(tag) -> <<"(\\{tag,\\s*\"v)([^\"]+)(\"\\})">>;
pattern(requirement) -> ~B'(\{zev[a-z_]*,\s*"~> )([^"]+)("\})';
pattern(cli) -> ~B'(version\(\)\s*->\s*")([^"]+)(")';
pattern(link) -> <<"(github\\.com/hegyessy/zev/blob/v)([^/]+)(/)">>;
pattern(release_text) -> <<"(<code>v)([0-9][^<]+)(</code> is the release to use)">>;
pattern(availability) -> ~B'(<code>v)([0-9][^<]+)(</code> includes these account features)'.

values(Source, recipe_pin) ->
    case recipe_pin(Source) of
        {ref, _} -> [];
        {tag, <<"v", Version/binary>>} -> valid_version(Version), [Version]
    end;
values(Source, Kind) ->
    case re:run(Source, pattern(Kind), [global, {capture, [2], binary}]) of
        nomatch -> [];
        {match, Matches} -> [V || [V] <- Matches]
    end.

replace(_, availability, Version) ->
    iolist_to_binary(["<p>Ze'ev <code>v", Version,
        "</code> includes these account features. Follow <a href=\"/docs/installation\">Install Ze'ev</a>, then continue with this guide.</p>\n"]);
replace(Source, recipe_pin, Version) ->
    %% Source-only recipes use a reviewed immutable revision. A coordinated
    %% version change makes newly generated apps use its matching release tag.
    recipe_pin(Source),
    iolist_to_binary(io_lib:format("{tag, ~tp}.~n", [binary_to_list(<<"v", Version/binary>>)]));
replace(Source, Kind, Version) ->
    case re:run(Source, pattern(Kind), [global, {capture, [2], index}]) of
        nomatch -> Source;
        {match, Matches} ->
            %% Work backwards so each captured byte offset stays valid.
            lists:foldr(fun([{Start, Length}], Bytes) ->
                <<Before:Start/binary, _:Length/binary, After/binary>> = Bytes,
                <<Before/binary, Version/binary, After/binary>>
            end, Source, Matches)
    end.

recipe_pin(Source) ->
    try
        {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Source)),
        {ok, {Kind, Value}} = erl_parse:parse_term(Tokens),
        true = is_list(Value),
        Bytes = unicode:characters_to_binary(Value),
        case Kind of
            ref -> match = re:run(Bytes, ~S"^[0-9a-f]{40}$", [{capture, none}]);
            tag -> <<"v", Version/binary>> = Bytes, valid_version(Version)
        end,
        {Kind, Bytes}
    catch _:_ -> error({release_metadata, ~"Supabase recipe needs a full reviewed revision or a release tag"}) end.

targets(Root) ->
    Wild = fun(Glob) -> filelib:wildcard(filename:join(Root, Glob)) end,
    Fixed = fun(Path, Kind) -> {filename:join(Root, Path), Kind, true} end,
    Docs = lists:sort([filename:join(Root, "README.md")] ++ Wild("docs/*.md") ++
        Wild("docs/contributing/*.md") ++
        [P || P <- Wild("docs/site/priv/docs/snippets/*.txt"),
            not lists:prefix("history_", filename:basename(P))] ++
        Wild("docs/site/priv/views/docs/*.mustache") ++ Wild("docs/site/priv/views/docs/*.md")),
    [{P, manifest, true} || P <- Wild("apps/*/src/*.app.src")] ++
        [Fixed("docs/site/src/zev_docs.app.src", manifest)] ++
        [{P, requirement, false} || P <- Wild("apps/*/rebar.config")] ++
        [Fixed("apps/zev_cli/src/zev_cli.erl", cli),
         Fixed("apps/zev_cli/test/zev_cli_tests.erl", requirement),
         Fixed("apps/zev_cli/priv/templates/rebar.config.tpl", requirement),
         Fixed("apps/zev_cli/priv/templates/tailwind.config.script.tpl", requirement),
         Fixed("apps/zev_cli/priv/templates/README.md.tpl", link),
         {filename:join(Root, "apps/zev_cli/priv/supabase/runtime-pin.term"), recipe_pin, false},
         {filename:join(Root, "docs/site/priv/views/supabase/availability.mustache"), availability, false}] ++
        [{P, Kind, false} || P <- Docs, Kind <- [tag, requirement, link, release_text]].

availability_errors(Root) ->
    Path = filename:join(Root, "docs/site/priv/views/supabase/availability.mustache"),
    Source = read(Path),
    Preview = lists:any(fun(Text) -> binary:match(Source, Text) =/= nomatch end,
        [~"These account features are awaiting release.", ~"supabase-preview.md"]),
    Pin = recipe_pin(read(filename:join(Root, "apps/zev_cli/priv/supabase/runtime-pin.term"))),
    case {Pin, Preview, values(Source, availability)} of
        {{ref, _}, true, []} -> [];
        {{tag, _}, false, [_]} -> [];
        _ -> [io_lib:format("~ts: availability must match the recipe's preview or release tag", [relative(Root, Path)])]
    end.

relative(Root, Path) -> filename:join(lists:nthtail(length(filename:split(Root)), filename:split(Path))).
read(Path) -> {ok, Bytes} = file:read_file(Path), Bytes.
consult(Path) -> {ok, Terms} = file:consult(Path), Terms.
