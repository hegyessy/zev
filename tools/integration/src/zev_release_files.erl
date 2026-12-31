%% Release preparation and pin updates; historical files remain immutable.
-module(zev_release_files).
-include_lib("kernel/include/file.hrl").
-export([version_key/1, next_version/2, impact/1, slug/1, read_plan/1, prepare/2, formula/3]).

version_key(V) ->
    Pattern = "\\A(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\\.[0-9A-Za-z-]+)*))?\\z",
    case re:run(V, Pattern, [{capture, [1,2,3,4], binary}]) of
        {match, [A,B,C,Pre]} ->
            Parts = case Pre of <<>> -> []; _ -> binary:split(Pre, <<".">>, [global]) end,
            {binary_to_integer(A), binary_to_integer(B), binary_to_integer(C), Parts =:= [],
                [identifier(P) || P <- Parts]};
        nomatch -> fail("Use a SemVer version without v, e.g. 0.1.0-alpha.9")
    end.
identifier(P) ->
    case re:run(P, "\\A[0-9]+\\z", [{capture, none}]) of
        match ->
            case P of <<"0", _, _/binary>> -> fail("Numeric prerelease identifiers cannot have leading zeroes"); _ -> ok end,
            {0, binary_to_integer(P)};
        nomatch -> {1, P}
    end.

%% Release impact is reviewed on PRs; version zero keeps breaking changes minor.
next_version(V, Impact) ->
    {Major, Minor, Patch, Final, _} = version_key(V),
    Parts = case {Final, Impact, Major} of
        {false, _, _} -> {Major, Minor, Patch};
        {true, fix, _} -> {Major, Minor, Patch + 1};
        {true, feature, _} -> {Major, Minor + 1, 0};
        {true, breaking, 0} -> {0, Minor + 1, 0};
        {true, breaking, _} -> {Major + 1, 0, 0};
        {true, internal, _} -> fail("Only internal changes were merged; there is no automatic release")
    end,
    {A, B, C} = Parts,
    bytes(io_lib:format("~B.~B.~B", [A, B, C])).

impact(#{<<"number">> := Number, <<"labels">> := Labels}) ->
    Release = [Name || #{<<"name">> := Name} <- Labels,
        string:prefix(Name, <<"release:">>) =/= nomatch],
    case Release of
        [<<"release:fix">>] -> fix;
        [<<"release:feature">>] -> feature;
        [<<"release:breaking">>] -> breaking;
        [<<"release:internal">>] -> internal;
        _ -> fail(io_lib:format("PR #~B needs exactly one of release:fix, release:feature, release:breaking, release:internal; found ~tp", [Number, Release]))
    end.

slug(V) -> binary:replace(short(V), <<".">>, <<"-">>, [global]).
short(<<"0.1.0-", Rest/binary>>) -> Rest;
short(V) -> V.

read_plan(Root) ->
    try
        Plan = json:decode(ordinary(Root, ".release/plan.json")),
        [<<"notes">>, <<"previous_version">>, <<"schema">>, <<"version">>] = lists:sort(maps:keys(Plan)),
        #{<<"schema">> := 1, <<"version">> := V, <<"previous_version">> := P,
            <<"notes">> := <<".release/notes.md">>} = Plan,
        true = version_key(V) > version_key(P),
        V = zev_release_metadata:check(Root),
        true = string:trim(ordinary(Root, ".release/notes.md")) =/= <<>>,
        Plan
    catch Class:Reason -> fail(io_lib:format("Invalid release plan: ~p:~tp", [Class, Reason])) end.
ordinary(Root, Name) ->
    Path = filename:join(Root, Name),
    {ok, #file_info{type = regular}} = file:read_link_info(Path),
    zev_tool_files:read(Path).

prepare(Root, V) ->
    Previous = zev_release_metadata:check(Root),
    require(version_key(V) > version_key(Previous), [V, " must be newer than ", Previous]),
    Changelog = path(Root, "CHANGELOG.md"),
    {Section, Changes} = case re:run(read(Changelog), "(?ms)^## Unreleased\\n(.*?)(?=^## |\\z)", [{capture, [0,1], binary}]) of
        {match, [S,C]} -> {S, string:trim(C)};
        nomatch -> {<<>>, <<>>}
    end,
    require(Changes =/= <<>>, "Add user-facing changes under CHANGELOG.md: Unreleased first"),
    maps:foreach(fun write/2, zev_release_metadata:plan(Root, V)),
    replace(Changelog, Section, ["## Unreleased\n\n## ", V, "\n\n", Changes, "\n\n"]),
    Slug = slug(V), OldSlug = slug(Previous),
    Upgrade = ["From the app directory, run `bin/zev upgrade ", V,
        " --dry-run`, then `bin/zev upgrade ", V, "`. The command updates all direct ",
        "Ze’ev pins, resolves dependencies, and runs the app's tests. Review and commit ",
        "`rebar.config`, `rebar.config.script` when present, and `rebar.lock`.\n\n",
        "For the first upgrade from alpha.9 or an older project CLI, manually set every ",
        "Ze’ev tag in both configuration files to `v", V, "`, including optional ",
        "libraries such as `zev_tailwind`. Run `rebar3 upgrade` with all directly ",
        "declared Ze’ev packages, then `bin/zev test`. Subsequent upgrades can use ",
        "`bin/zev upgrade`. Updating Homebrew only upgrades the global CLI.\n\n",
        "Apply release-specific configuration or data migration steps separately; ",
        "restart development servers and rebuild packaged releases. Review the ",
        "compatibility notes above and the ",
        "[upgrade guide](https://github.com/hegyessy/zev/blob/v", V, "/README.md#upgrade-an-app).\n"],
    write(path(Root, ".release/notes.md"), ["# Ze'ev ", V, "\n\n", Changes, "\n\n## Upgrade\n\n", Upgrade]),
    write(path(Root, ".release/plan.json"), [json:format(#{schema => 1, version => V,
        previous_version => Previous, notes => <<".release/notes.md">>}), "\n"]),
    Page = path(Root, ["docs/site/priv/views/docs/history/", Slug, ".md"]),
    require(file:read_link_info(Page) =:= {error, enoent}, ["Release page already exists: ", Page]),
    %% The changelog links to files from the repository root. The history
    %% page lives under /docs and needs the corresponding site routes.
    PageLinks = re:replace(Changes, ~B"\]\(docs/site/priv/views/docs/([a-z0-9-]+)\.md(?=[#)])",
        ~B"](/docs/\1", [global, {return, binary}]),
    %% Other repository files have no page, so link to the released source.
    SiteChanges = re:replace(PageLinks, ~B"\]\((?![a-z]+:|[/#])",
        ["](https://github.com/hegyessy/zev/blob/v", V, "/"], [global, {return, binary}]),
    write(Page, ["Release ", V, ".\n\n## Changes {#changes}\n\n", SiteChanges,
        "\n\n## Upgrade {#upgrade}\n\n", Upgrade]),
    write(path(Root, ["docs/releases/v", V, ".md"]), ["# Ze'ev ", V, "\n\n",
        "[Release notes](http://localhost:8080/docs/release-", Slug, ") and ",
        "[upgrade instructions](http://localhost:8080/docs/release-", Slug, "#upgrade) ",
        "live in the documentation site.\n"]),
    Entry = ["        (entry(<<\"release-", Slug, "\">>, <<\"Release ", V, "\">>, <<\"Release history\">>,\n",
        "            <<\"Release changes and coordinated upgrade instructions.\">>,\n",
        "            [{<<\"changes\">>, <<\"Changes\">>}, {<<\"upgrade\">>, <<\"Upgrade\">>}]))\n",
        "            #{template => <<\"docs/history/", Slug, "\">>, engine => markdown}"],
    replace(path(Root, "docs/site/src/zev_docs_catalog.erl"), <<"\n    ].\n">>, [",\n", Entry, "\n    ].\n"]),
    History = path(Root, "docs/site/priv/views/docs/release-history.mustache"),
    replace(History, <<"<ul><li>">>, ["<ul><li><a href=\"/docs/release-", Slug, "\">", V,
        "</a> — release changes and upgrade instructions.</li><li>"]),
    replace_match(History, "(?s)<p><code>v[^<]+</code> is the release to use.*?</p>",
        ["<p><code>v", V, "</code> is the release to use for current installation examples. ",
        "Read the <a href=\"/docs/release-", Slug, "\">release notes</a> before upgrading.</p>"]),
    Readme = path(Root, "README.md"),
    write(Readme, replacements(read(Readme), [
        {["/docs/release-", OldSlug], ["/docs/release-", Slug]},
        {["[", short(Previous), " release notes]"], ["[", V, " release notes]"]},
        {["[", Previous, " release notes]"], ["[", V, " release notes]"]}])),
    Map = path(Root, "docs/README.md"), Prefix = bytes(["| `releases/v", Previous, ".md` |"]),
    [OldLine] = [L || L <- binary:split(read(Map), <<"\n">>, [global]), string:prefix(L, Prefix) =/= nomatch],
    replace(Map, OldLine, [OldLine, "\n| `releases/v", V,
        ".md` | App developers reading release notes | `/docs/release-", Slug, "` |"]),
    read_plan(Root).

formula(Root, V, Sha) ->
    Formula = path(Root, "Formula/zev.rb"),
    {match, [Previous]} = re:run(read(Formula), "(?m)^  version \"([^\"]+)\"$", [{capture, [1], binary}]),
    require(version_key(Previous) =< version_key(V), "Homebrew is already newer; refusing to downgrade it"),
    [replace_capture(Formula, Pattern, Value) || {Pattern, Value} <- [
        {"(?m)tag:\\s*\"([^\"]+)\"\\s*,", bytes(["v", V])},
        {"(?m)revision:\\s*\"([^\"]+)\"\\s*$", Sha},
        {"(?m)^  version \"([^\"]+)\"$", V}]],
    Readme = path(Root, "README.md"),
    write(Readme, replacements(read(Readme), [
        {["/v", Previous, "/"], ["/v", V, "/"]}, {["/v", Previous, ".md"], ["/v", V, ".md"]},
        {["guides for ", short(Previous)], ["guides for ", V]}, {["guides for ", Previous], ["guides for ", V]},
        {["[", short(Previous), " release notes]"], ["[", V, " release notes]"]},
        {["[", Previous, " release notes]"], ["[", V, " release notes]"]}])), ok.

replace_capture(Path, Pattern, Value) ->
    case re:run(read(Path), Pattern, [global, {capture, [1], index}]) of
        {match, [[{Start, Length}]]} ->
            <<Before:Start/binary, _:Length/binary, After/binary>> = read(Path),
            write(Path, [Before, Value, After]);
        _ -> fail(["File shape changed; review the updater: ", Path])
    end.
replace_match(Path, Pattern, Value) ->
    {match, [[Match]]} = re:run(read(Path), Pattern, [global, {capture, [0], binary}]),
    replace(Path, Match, Value).
replacements(Source, Pairs) -> lists:foldl(fun({Old, New}, S) -> binary:replace(S, bytes(Old), bytes(New), [global]) end, Source, Pairs).
path(Root, Name) -> filename:join(Root, unicode:characters_to_list(Name)).
read(P) -> zev_tool_files:read(P).
write(P, S) -> zev_tool_files:write(P, bytes(S)).
replace(P, A, B) -> zev_tool_files:replace(P, A, bytes(B)).
bytes(S) -> unicode:characters_to_binary(S).
require(true, _) -> ok;
require(false, Message) -> fail(Message).
fail(Message) -> error({release, bytes(Message)}).
