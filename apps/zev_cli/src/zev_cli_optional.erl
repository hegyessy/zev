%% Optional setup plans preserve application-owned source and compose with generators.
-module(zev_cli_optional).
-moduledoc false.
-compile(warn_missing_doc).
-export([plan/3, collection/5]).

-doc false.
plan(#{root := Root, build_root := BuildRoot, app := App} = Project, Features, Existing) ->
    case Root =:= BuildRoot of
        true -> ok;
        false -> fail("Optional setup cannot safely edit a shared build_root. Add the packages and application wiring manually at the shared build root.")
    end,
    true = lists:all(fun(F) -> lists:member(F, [sessions, data, html, model, live, channels, content, export]) end, Features),
    Packages = lists:usort(lists:append([packages(F) || F <- Features])),
    Config = read(Root, "rebar.config", Existing),
    ConfigTerms = terms(Config, "rebar.config"),
    DepsNode = property(deps, ConfigTerms, "rebar.config"),
    BaseDeps = literal_list(DepsNode, "rebar.config deps"),
    require(lists:any(fun zev_cli_deps:framework_dep/1, BaseDeps),
        "Optional setup needs literal Ze'ev versions, release tags or full commit refs in rebar.config. Add packages manually for dynamically supplied pins."),
    {Before, Pins} = inspected(Root, Config),
    Effective = proplists:get_value(deps, Before, []),
    require(lists:all(fun(D) -> lists:member(D, Effective) end, BaseDeps),
        "The config script replaces dependency declarations. Add optional dependencies manually."),
    Urls = lists:usort([maps:get(url, P) || P <- Pins]),
    Revisions = lists:usort([maps:get(revision, P) || P <- Pins]),
    require(length(Urls) =:= 1 andalso length(Revisions) =:= 1,
        "Optional packages require every Ze'ev dependency to use one source and an identical version, release tag or full commit ref. Align the existing pins first."),
    checkout_check(Root),
    [Url] = Urls, [Revision] = Revisions,
    %% A release already brings matching views through zev. A source preview
    %% can otherwise resolve a released Mustache without the live bindings.
    Live = lists:member(live, Features),
    Dependencies = case {Live, Revision} of
        {true, {ref, _}} -> [zev_mustache, zev_view | Packages];
        _ -> Packages
    end,
    Missing = [P || P <- Dependencies, not lists:any(fun(D) -> dep_name(D) =:= P end, Effective)],
    Added = [zev_cli_deps:dependency(P, Url, Revision) || P <- Missing],
    PlannedConfig = insert_list(Config, DepsNode, [format(D) || D <- Added]),
    P0 = put(Root, "rebar.config", PlannedConfig, Existing),
    P1 = applications(Root, App, Packages, P0),
    P2 = case lists:member(sessions, Features) orelse Live of
        true -> sessions(Root, App, P1);
        false -> P1
    end,
    P3 = case lists:member(data, Features) of
        true -> ignore_database(Root, P2);
        false -> P2
    end,
    FinalConfig = read(Root, "rebar.config", P3),
    {After, _} = inspected(Root, FinalConfig),
    require(lists:sort(proplists:get_value(deps, After, [])) =:= lists:sort(Effective ++ Added),
        "The config script computes or overrides dependencies after setup. Add optional packages manually."),
    Plan = case Live of
        true -> live(Root, App, P3, maps:get(live_template, Project, false));
        false -> P3
    end,
    %% Rebar keeps a transitive lock even when the app adds a direct ref.
    %% Leave the lockfile to Rebar and include the next step in the preview.
    AddedViews = lists:member(zev_mustache, Missing) orelse lists:member(zev_view, Missing),
    Next = case AddedViews andalso filelib:is_regular(filename:join(Root, "rebar.lock")) of
        true -> "Refresh the locked view packages for this commit before building.\n"
                "    rebar3 upgrade zev_mustache,zev_view\n";
        false -> []
    end,
    {Plan, Next}.

packages(export) -> [zev_static];
packages(content) -> [zev_content, zev_markdown, zev_frontmatter];
packages(channels) -> [zev_channels, zev_websocket];
packages(live) -> [zev_live, zev_html, zev_session, zev_csrf];
packages(sessions) -> [zev_session, zev_csrf];
packages(data) -> [zev_store, zev_sqlite];
packages(model) -> [zev_store];
packages(html) -> [zev_html].

inspected(Root, Config) ->
    case zev_cli_deps:inspect_setup(Root, #{"rebar.config" => Config}) of
        {ok, #{config := Terms, deps := Pins}} -> {Terms, Pins};
        {error, Message} -> fail(["Cannot install optional packages: ", Message])
    end.

checkout_check(Root) ->
    Paths = filelib:wildcard(filename:join([Root, "_checkouts", "*"])),
    require(not lists:any(fun(P) -> zev_cli_deps:is_zev(list_to_atom(filename:basename(P))) end, Paths),
        "Local _checkouts override Ze'ev packages. Configure those checkout dependencies manually or remove the overrides first.").

applications(Root, App, Packages, Plan) ->
    Path = "src/" ++ App ++ ".app.src",
    require(read_optional(Root, Path ++ ".script", Plan) =:= missing,
        "An application source script can override runtime dependencies. Configure applications manually; resource generation can use --manual-setup."),
    Source = read(Root, Path, Plan),
    Props = case terms(Source, Path) of
        [{tuple, _, [{atom, _, application}, {atom, _, Name}, Properties]}] ->
            require(atom_to_list(Name) =:= App, "The application name does not match .zev."),
            list_nodes(Properties, Path);
        _ -> unsafe(Path)
    end,
    Apps = property(applications, Props, Path),
    Existing = literal_list(Apps, Path),
    require(lists:all(fun is_atom/1, Existing), "The applications list must contain literal application names."),
    New = insert_list(Source, Apps, [atom_to_list(P) || P <- Packages, not lists:member(P, Existing)]),
    put(Root, Path, New, Plan).

sessions(Root, App, Plan) ->
    Path = "src/" ++ App ++ ".erl",
    Source = read(Root, Path, Plan),
    Setting = "sessions => #{store => memory, origin => development}",
    New = case config(Source, Path) of
        {function, _, config, 0, [{clause, _, [], [], Body}]} ->
            case lists:last(Body) of
                {map, Anno, Fields} ->
                    Keys = [map_key(F, Path) || F <- Fields],
                    require(length(Keys) =:= length(lists:usort(Keys)), "Duplicate config/0 settings require manual optional setup."),
                    case lists:member(sessions, Keys) of
                        true -> Source;
                        false -> insert(Source, map_start(Source, Anno, Path),
                            [Setting, case Fields of [] -> ""; _ -> ", " end])
                    end;
                _ -> fail("Cannot safely add sessions. config/0 must end in a literal map; retain custom configuration and add sessions manually.")
            end;
        missing -> add_config(Source, Setting, Path);
        _ -> fail("Cannot safely add sessions to config/0 with multiple clauses. Add sessions manually.")
    end,
    put(Root, Path, New, Plan).


live(Root, App, Plan, Template) ->
    Path = "src/" ++ App ++ ".erl",
    Source = read(Root, Path, Plan),
    Map = case config(Source, Path) of
        {function, _, config, 0, [{clause, _, [], [], Body}]} -> lists:last(Body);
        _ -> fail("Cannot inspect config/0 for live setup. Configure sessions and static.include manually; use --manual-setup for generation.")
    end,
    New = case Map of
        {map, MapAnno, Fields} ->
            Keys = [map_key(F, Path) || F <- Fields],
            require(length(Keys) =:= length(lists:usort(Keys)), "Duplicate configuration requires manual live setup."),
            require(not Template orelse discovers_host(Fields),
                "Automatic --path setup needs Mustache discovery in priv/views. Omit --path to place the component yourself."),
            [Session] = [V || {map_field_assoc, _, {atom, _, sessions}, V} <- Fields],
            require(is_tuple(Session) andalso element(1, Session) =:= map,
                "Sessions are disabled or computed. Configure sessions manually for live components and use --manual-setup for generation."),
            case [V || {map_field_assoc, _, {atom, _, static}, V} <- Fields] of
                [] -> insert(Source, map_start(Source, MapAnno, Path),
                    ["static => #{include => [fun zev_live:assets/0]}, "]);
                [{map, StaticAnno, StaticFields}] ->
                    StaticKeys = [map_key(F, Path) || F <- StaticFields],
                    require(length(StaticKeys) =:= length(lists:usort(StaticKeys)), "Duplicate static settings require manual live setup."),
                    case [V || {map_field_assoc, _, {atom, _, include}, V} <- StaticFields] of
                        [] -> insert(Source, map_start(Source, StaticAnno, Path),
                            ["include => [fun zev_live:assets/0]", case StaticFields of [] -> ""; _ -> ", " end]);
                        [Include] ->
                            Entries = list_nodes(Include, "static.include"),
                            Matches = [E || E = {'fun', _, {function, {atom, _, zev_live}, {atom, _, assets}, {integer, _, 0}}} <- Entries],
                            require(length(Matches) =< 1, "Duplicate live assets require manual setup."),
                            case Matches of [] -> insert_list(Source, Include, ["fun zev_live:assets/0"]); _ -> Source end
                    end;
                _ -> fail("Static assets are disabled or computed. Configure static.include manually; use --manual-setup for generation.")
            end;
        _ -> fail("Cannot inspect config/0 for live setup. Configure sessions and static.include manually; use --manual-setup for generation.")
    end,
    put(Root, Path, New, Plan).

%% A generated GET is useful only if the app will load its new template.
%% Never evaluate application code or extend a fixed template allowlist.
discovers_host(Fields) ->
    case [V || {map_field_assoc, _, {atom, _, views}, V} <- Fields] of
        [] -> true;
        [{map, _, Views}] -> lists:all(fun host_setting/1, Views);
        _ -> false
    end.

host_setting({map_field_assoc, _, {atom, _, layout}, _}) -> true;
host_setting({map_field_assoc, _, {atom, _, engine}, {atom, _, mustache}}) -> true;
host_setting({map_field_assoc, _, {atom, _, directory}, Path}) ->
    lists:member(host_literal(Path), ["priv/views", ~"priv/views"]);
host_setting({map_field_assoc, _, {atom, _, engines}, {map, _, Engines}}) ->
    lists:all(fun
        ({map_field_assoc, _, {atom, _, mustache}, Registration}) ->
            host_literal(Registration) =:= {zev_mustache, #{}};
        ({map_field_assoc, _, {atom, _, _}, _}) -> true;
        (_) -> false
    end, Engines);
host_setting(_) -> false.

host_literal(Node) ->
    try erl_parse:normalise(Node)
    catch error:_ -> unknown
    end.

map_key({map_field_assoc, _, {atom, _, Key}, _}, _) -> Key;
map_key(_, Path) -> unsafe(Path).

add_config(Source, Setting, Path) ->
    Imports = case zev_cli_scaffold:module_attributes(import, app_module(Source, Path)) of
        {ok, Values} -> [Functions || {_, Functions} <- Values];
        unread -> unsafe(Path)
    end,
    require(not lists:any(fun(Functions) -> lists:member({config, 0}, Functions) end, Imports),
        "Cannot add a local config/0 because it is imported. Preserve the import and configure sessions manually; resource generation can use --manual-setup."),
    Scanned = scan_forms(Source, Path),
    ModuleTokens = case [Ts || Ts = [{'-', _}, {atom, _, module} | _] <- Scanned] of
        [Ts] -> Ts;
        _ -> unsafe(Path)
    end,
    Dot = lists:last(ModuleTokens),
    WithExport = insert(Source, offset(Source, element(2, Dot)) + 1, "\n-export([config/0])."),
    iolist_to_binary([WithExport, "\nconfig() ->\n    #{", Setting, "}.\n"]).

ignore_database(Root, Plan) ->
    Ignore = read_optional(Root, ".gitignore", Plan),
    NewIgnore = case Ignore of
        missing -> <<"/data/\n">>;
        _ -> case lists:member(<<"/data/">>, [string:trim(L) || L <- binary:split(Ignore, <<"\n">>, [global])]) of
            true -> Ignore;
            false -> iolist_to_binary([Ignore, "\n/data/\n"])
        end
    end,
    put(Root, ".gitignore", NewIgnore, Plan).

%% AST annotations identify insertion positions; existing source bytes stay intact.
insert_list(Source, Node, Entries) ->
    Nodes = list_nodes(Node, "literal list"),
    case Entries of
        [] -> Source;
        _ -> insert(Source, offset(Source, element(2, Node)) + 1,
            [lists:join(", ", Entries), case Nodes of [] -> ""; _ -> ", " end])
    end.

list_nodes({nil, _}, _) -> [];
list_nodes({cons, _, Head, Tail}, Path) -> [Head | list_nodes(Tail, Path)];
list_nodes(_, Path) -> unsafe(Path).
literal_list(Node, Path) -> [normal(N, Path) || N <- list_nodes(Node, Path)].
normal(Node, Path) -> try erl_parse:normalise(Node) catch _:_ -> unsafe(Path) end.
property(Key, Nodes, Path) ->
    case optional_property(Key, Nodes, Path) of missing -> unsafe(Path); Node -> Node end.
optional_property(Key, Nodes, Path) ->
    case [Items || {tuple, _, [{atom, _, K} | _] = Items} <- Nodes, K =:= Key] of
        [] -> missing;
        [[_, Value]] -> Value;
        _ -> unsafe(Path)
    end.

terms(Source, Path) ->
    [case erl_parse:parse_exprs(Tokens) of {ok, [Expr]} -> Expr; _ -> unsafe(Path) end ||
        Tokens <- scan_forms(Source, Path)].

%% Only config/0 has to be read as written. The rest of the application
%% module may use macros and conditional compilation.
app_module(Source, Path) ->
    case zev_cli_scaffold:scan_module(unicode:characters_to_list(Source)) of
        {ok, _, Module} -> Module;
        error -> unsafe(Path)
    end.
config(Source, Path) ->
    case zev_cli_scaffold:module_function(config, 0, app_module(Source, Path)) of
        {ok, Function} -> Function;
        missing -> missing;
        {error, Why} ->
            fail(["Cannot safely edit ", Path, ": ", Why, ". Generators read config/0 exactly as written: "
                "they do not expand macros or choose between -ifdef branches. Define config/0 once, without "
                "macros and outside -ifdef, or configure optional packages manually; no files were changed."])
    end.

scan_forms(Source, Path) ->
    case erl_scan:string(unicode:characters_to_list(Source), {1, 1}, [text]) of
        {ok, Tokens, _} -> split_forms(Tokens, [], [], Path);
        _ -> unsafe(Path)
    end.
split_forms([], [], Acc, _) -> lists:reverse(Acc);
split_forms([{dot, _} = Dot | Rest], Current, Acc, Path) ->
    split_forms(Rest, [], [lists:reverse([Dot | Current]) | Acc], Path);
split_forms([T | Rest], Current, Acc, Path) -> split_forms(Rest, [T | Current], Acc, Path);
split_forms(_, _, _, Path) -> unsafe(Path).

%% The map annotation points to '#'. A line break or a comment can
%% separate it from the opening brace, so use the brace token itself.
map_start(Source, Anno, Path) ->
    Location = erl_anno:location(Anno),
    Tokens = lists:append(scan_forms(Source, Path)),
    case lists:dropwhile(fun(T) -> erl_anno:location(element(2, T)) =/= Location end, Tokens) of
        [{'#', _}, {'{', Brace} | _] -> offset(Source, Brace) + 1;
        _ -> unsafe(Path)
    end.

offset(Source, Anno) ->
    {Line, Column} = erl_anno:location(Anno),
    Lines = binary:split(Source, <<"\n">>, [global]),
    Previous = lists:sublist(Lines, Line - 1),
    Prefix = unicode:characters_to_binary(lists:sublist(unicode:characters_to_list(lists:nth(Line, Lines)), Column - 1)),
    lists:sum([byte_size(L) + 1 || L <- Previous]) + byte_size(Prefix).
insert(Source, Offset, Text) ->
    <<Before:Offset/binary, After/binary>> = Source,
    iolist_to_binary([Before, Text, After]).
format(Term) -> io_lib:format("~tp", [Term]).
dep_name(Term) when is_tuple(Term), tuple_size(Term) > 0 -> element(1, Term);
dep_name(Term) -> Term.

read(Root, Path, Plan) ->
    case read_optional(Root, Path, Plan) of missing -> unsafe(Path); Data -> Data end.
read_optional(Root, Path, Plan) ->
    case lists:keyfind(Path, 2, Plan) of
        {create, _, Data, _} -> iolist_to_binary(Data);
        {replace, _, _, Data} -> iolist_to_binary(Data);
        false -> case file:read_file(filename:join(Root, Path)) of
            {ok, Data} -> Data;
            {error, enoent} -> missing;
            _ -> unsafe(Path)
        end
    end.
put(Root, Path, New0, Plan) ->
    New = iolist_to_binary(New0),
    case lists:keyfind(Path, 2, Plan) of
        {create, _, _, Mode} -> lists:keyreplace(Path, 2, Plan, {create, Path, New, Mode});
        {replace, _, Old, _} ->
            case New =:= Old of
                true -> lists:keydelete(Path, 2, Plan);
                false -> lists:keyreplace(Path, 2, Plan, {replace, Path, Old, New})
            end;
        false -> case read_optional(Root, Path, []) of
            New -> Plan;
            missing -> Plan ++ [{create, Path, New, 8#644}];
            Old -> Plan ++ [{replace, Path, Old, New}]
        end
    end.
require(true, _) -> ok;
require(false, Message) -> fail(Message).
unsafe(Path) -> fail(["Cannot safely edit ", Path, ". Use literal declarations or configure optional packages manually; no files were changed."]).
fail(Message) -> throw({cli_error, Message}).

%% Extend only literal configuration maps; preserve all application-owned bytes.
-doc false.
collection(Root, App, Alias, Settings, Plan) ->
    Path = "src/" ++ App ++ ".erl",
    Source = read(Root, Path, Plan),
    require(Alias =/= mustache, "The mustache renderer alias is reserved. Choose another collection NAME."),
    Setting = ["content => #{", atom_to_list(Alias), " => ", format(Settings), "}"],
    New = case config(Source, Path) of
        missing -> add_config(Source, Setting, Path);
        {function, _, config, 0, [{clause, _, [], [], Body}]} ->
            case lists:last(Body) of
                {map, Anno, Fields} ->
                    Keys = [map_key(F, Path) || F <- Fields],
                    require(length(Keys) =:= length(lists:usort(Keys)), "Duplicate config settings require manual content setup."),
                    content_alias(Fields, Alias, Path),
                    case [V || {map_field_assoc, _, {atom, _, content}, V} <- Fields] of
                        [] -> insert(Source, map_start(Source, Anno, Path),
                            [Setting, case Fields of [] -> ""; _ -> ", " end]);
                        [{map, ContentAnno, Collections}] ->
                            Names = [map_key(F, Path) || F <- Collections],
                            require(not lists:member(Alias, Names), "This content collection already exists. Choose another NAME."),
                            require(length(Names) =:= length(lists:usort(Names)), "Duplicate content collections require manual setup."),
                            insert(Source, map_start(Source, ContentAnno, Path),
                                [atom_to_list(Alias), " => ", format(Settings), case Collections of [] -> ""; _ -> ", " end]);
                        _ -> fail("Cannot safely extend computed content configuration. Use a literal content map; no files were changed.")
                    end;
                _ -> fail("Cannot safely configure content. config/0 must end in a literal map; no files were changed.")
            end;
        _ -> fail("Cannot safely configure content with multiple config/0 clauses; no files were changed.")
    end,
    put(Root, Path, New, Plan).

content_alias(Fields, Alias, Path) ->
    case [V || {map_field_assoc, _, {atom, _, views}, V} <- Fields] of
        [] -> ok;
        [{map, _, Views}] ->
            [begin
                case Key of
                    engine -> require(normal(Value, Path) =/= Alias,
                        "This NAME is already the default view engine. Choose another collection NAME.");
                    engines ->
                        case Value of
                            {map, _, Engines} -> require(not lists:member(Alias, [map_key(E, Path) || E <- Engines]),
                                "This NAME is already a view engine. Choose another collection NAME.");
                            _ -> fail("Cannot inspect computed view engines for content setup; use literal declarations.")
                        end;
                    _ -> ok
                end
            end || {map_field_assoc, _, {atom, _, Key}, Value} <- Views];
        _ -> fail("Content setup requires an inspectable views map with views enabled.")
    end.
