-module(zev_docs_catalog_tests).
-include_lib("eunit/include/eunit.hrl").

documentation_test_() ->
    {setup, fun() ->
        {ok, _} = application:ensure_all_started(zev),
        zev:compile(zev_docs, #{port => 0})
    end, fun(_) -> ok end, fun(App) ->
        [{binary_to_list(maps:get(slug, Page)), fun() -> page(App, Page) end} ||
            Page <- zev_docs_catalog:catalog()] ++ [
            {"Literal code examples", fun() -> literal_examples(App) end},
            {"Supabase generated and existing-app journeys", fun() -> supabase_journeys(App) end},
            {"Cumulative Fieldnotes chapters", fun() -> learning_journey(App) end},
            {"Catalog and displayed snippets", fun catalog_integrity/0},
            {"Matching and maybe in the Erlang shell", fun matching_example/0},
            {"Standalone router snippet", fun router_example/0},
            {"Public path helper snippet", fun path_example/0},
            {"Form casting and redisplay snippet", fun form_example/0},
            {"Shared Live updates in the Erlang shell", fun shared_updates_example/0},
            {"Unknown guide", fun() ->
                ?assertMatch(#{status := 404, body := <<"Documentation page not found">>},
                    zev_web:handle(App, zev_web:request(get, <<"/docs/not-a-guide">>))),
                ?assertMatch(#{status := 405}, zev_web:handle(App, zev_web:request(post, <<"/docs/routing">>)))
            end},
            {"Docs asset prefix override", fun asset_prefix/0}
        ]
    end}.

matching_example() ->
    ?assertEqual({{~"Ada", ~"Research"}, incomplete, incomplete},
        shell_snippets(["matching.txt", "matching_maybe.txt"])).

router_example() ->
    ?assertEqual([{<<"GET">>, <<"/hello/:name">>, greeting}],
        shell_snippets(["router.txt", "router_inventory.txt"])).

path_example() ->
    ?assertEqual({<<"/members/Zo%C3%AB%2B100%25">>, <<"/zev/members/:id">>,
        <<"/zev/members/Zo%C3%AB%2B100%25">>}, shell_snippets(["router_paths.txt"])).

form_example() ->
    ?assertEqual({1, false}, shell_snippets(["form_cast.txt"])).

shared_updates_example() ->
    ?assertEqual(#{version => 1, tickets => [#{ticket => 7, reply => ~"Resolved"}]},
        shell_snippets(["channels_snapshots.txt"])),
    ?assertEqual(20, shell_snippets(["live_topics.txt", "live_batch.txt", "live_switch.txt"])),
    ?assertEqual({api, 0}, shell_snippets(["live_presence.txt"])),
    ?assertEqual(~B|<ul><li id="ticket-8">Fix &lt;search&gt;</li><li id="ticket-7">Call Ada</li></ul>|,
        shell_snippets(["live_rows.txt"])).

private_resource_snippets_test() ->
    Directory = filename:join(code:priv_dir(zev_docs), "docs/snippets"),
    Work = filename:join("_build", "private-resource-snippets-" ++
        integer_to_list(erlang:unique_integer([positive]))),
    Modules = [tasknotes_auth, tasknotes_login_page, tasknotes_logout,
        tasknotes_todo_page, tasknotes_logout_tests],
    Names = ["private_resource_auth.txt", "private_resource_login.txt",
        "private_resource_logout.txt", "private_resource_ownership.txt",
        "private_resource_logout_tests.txt"],
    ok = filelib:ensure_dir(filename:join(Work, "placeholder")),
    try
        lists:foreach(fun({Module, Name}) ->
            File = filename:join(Work, atom_to_list(Module) ++ ".erl"),
            {ok, _} = file:copy(filename:join(Directory, Name), File),
            {ok, Module, Beam} = compile:file(File, [binary, warnings_as_errors]),
            {module, Module} = code:load_binary(Module, File, Beam)
        end, lists:zip(Modules, Names)),
        ok = eunit:test(tasknotes_logout_tests)
    after
        lists:foreach(fun(Module) -> code:delete(Module), code:purge(Module) end, Modules),
        file:del_dir_r(Work)
    end.

shared_model_validation_snippet_test() ->
    Directory = filename:join(code:priv_dir(zev_docs), "docs/snippets"),
    {ok, Snippet} = file:read_file(filename:join(Directory, "model_shared_validation.txt")),
    Module = zev_docs_parcel_validation_example,
    Work = filename:join("_build", "model-validation-snippet-" ++
        integer_to_list(erlang:unique_integer([positive]))),
    File = filename:join(Work, atom_to_list(Module) ++ ".erl"),
    ok = filelib:ensure_dir(File),
    try
        ok = file:write_file(File, [~"""
            -module(zev_docs_parcel_validation_example).
            -export([schema/0, validate/1]).
            schema() -> #{table => parcels, fields => #{weight => #{type => integer, required => true}}}.

            """, Snippet]),
        {ok, Module, Beam} = compile:file(File, [binary, warnings_as_errors]),
        {module, Module} = code:load_binary(Module, File, Beam),
        Errors = fun(Input) -> maps:get(errors, zev_model:change(Module, Input)) end,
        ?assertEqual(#{}, Errors(#{weight => 0})),
        ?assertEqual(#{weight => nonnegative}, Errors(#{weight => -1})),
        ?assertEqual(#{weight => invalid_type}, Errors(#{weight => ~"heavy"})),
        ?assertEqual(#{weight => required}, Errors(#{}))
    after
        code:delete(Module), code:purge(Module), file:del_dir_r(Work)
    end.

%% Concept pages may display excerpts of a tutorial's files. Each blank-line
%% separated block must appear verbatim in its source so one example stays canonical.
excerpt_snippets_test() ->
    Directory = filename:join(code:priv_dir(zev_docs), "docs/snippets"),
    lists:foreach(fun({Excerpt, Source}) ->
        {ok, Text} = file:read_file(filename:join(Directory, Excerpt ++ ".txt")),
        {ok, Whole} = file:read_file(filename:join(Directory, Source ++ ".txt")),
        Blocks = [string:trim(Block, trailing, "\n") || Block <- binary:split(Text, ~"\n\n", [global])],
        ?assertMatch([_ | _], Blocks),
        [contains(Whole, Block) || Block <- Blocks]
    end, [{"live_routes", "live_app"}, {"model_rules", "records_model"},
            {"login_post", "private_resource_login"}, {"grouped_routes", "private_resource_app"}]).

%% The concept page's live module runs through its callbacks without HTTP.
live_greeting_snippet_test() ->
    Directory = filename:join(code:priv_dir(zev_docs), "docs/snippets"),
    Work = filename:join("_build", "live-greeting-snippet-" ++
        integer_to_list(erlang:unique_integer([positive]))),
    File = filename:join(Work, "fieldnotes_greeting_live.erl"),
    ok = filelib:ensure_dir(File),
    try
        {ok, _} = file:copy(filename:join(Directory, "live_greeting.txt"), File),
        {ok, fieldnotes_greeting_live, Beam} = compile:file(File, [binary, warnings_as_errors]),
        {module, fieldnotes_greeting_live} = code:load_binary(fieldnotes_greeting_live, File, Beam),
        Ctx = #{live => #{connected => false, region => ~"main"}, state => #{}},
        {ok, Initial} = fieldnotes_greeting_live:mount(Ctx),
        contains(iolist_to_binary(fieldnotes_greeting_live:render(Initial)), ~"Hello, stranger."),
        {ok, Typed} = fieldnotes_greeting_live:handle_event(~"preview", #{~"name" => ~"Zoë & Co"}, Initial),
        Html = iolist_to_binary(fieldnotes_greeting_live:render(Typed)),
        contains(Html, ~"<p role=\"status\">Hello, Zoë &amp; Co.</p>"),
        contains(Html, ~"id=\"greeting-main\""),
        contains(Html, ~"for=\"name-main\""),
        contains(Html, ~"id=\"name-main\""),
        contains(Html, ~"value=\"Zoë &amp; Co\""),
        contains(Html, ~"data-zev-change=\"preview\""),
        contains(Html, ~"data-zev-submit=\"preview\""),
        ?assertEqual({ok, Typed}, fieldnotes_greeting_live:handle_event(~"unknown", #{}, Typed)),
        ?assertEqual({ok, Typed}, fieldnotes_greeting_live:handle_event(~"preview", #{~"name" => [~"a", ~"b"]}, Typed)),
        ?assertNot(erlang:function_exported(fieldnotes_greeting_live, handle_info, 2))
    after
        code:delete(fieldnotes_greeting_live), code:purge(fieldnotes_greeting_live), file:del_dir_r(Work)
    end.

%% Run the displayed title search, keeping completions in the test
%% mailbox until the next input has been accepted.
-define(Search, fieldnotes_search_live).

search_test_() ->
    {setup, fun load_search/0, fun unload_search/1, [
        fun newest_only/0, fun cleared/0, fun departure/0, fun bad_input/0
    ]}.

load_search() ->
    Dir = filename:join("_build", "search-" ++ integer_to_list(erlang:unique_integer([positive]))),
    File = filename:join(Dir, "fieldnotes_search_live.erl"),
    ok = filelib:ensure_dir(File),
    Source = filename:join(code:priv_dir(zev_docs), "docs/snippets/live_search.txt"),
    {ok, _} = file:copy(Source, File),
    {ok, ?Search, Beam} = compile:file(File, [binary, warnings_as_errors, report]),
    {module, ?Search} = code:load_binary(?Search, File, Beam),
    Dir.

unload_search(Dir) ->
    code:delete(?Search),
    code:purge(?Search),
    file:del_dir_r(Dir).

mount_search() ->
    {ok, S} = ?Search:mount(#{live => #{connected => true, region => ~"main"}}),
    S.

type_query(Q, S) ->
    {ok, Next} = ?Search:handle_event(~"search", #{~"q" => Q}, S),
    Next.

completion(#{job := {Pid, Ref}}) ->
    receive {'DOWN', Ref, process, Pid, _} = Msg -> Msg
    after 3000 -> error(stuck_search)
    end.

newest_only() ->
    First = type_query(~"Lake", mount_search()),
    %% Pressing Enter while the same search is in flight keeps its result.
    ?assertEqual(First, type_query(~"Lake", First)),
    Middle = type_query(~"fail", First),
    Last = type_query(~"Hill", Middle),
    ?assertEqual(maps:get(job, First), maps:get(job, Last)),
    Reply = completion(First),
    {ok, Searching} = ?Search:handle_info(Reply, Last),
    ?assertEqual([~"Looking for ", ~"Hill", ~"…"], maps:get(text, Searching)),
    ?assertEqual({ok, Searching}, ?Search:handle_info(Reply, Searching)),
    {ok, Final} = ?Search:handle_info(completion(Searching), Searching),
    ?assertMatch(#{job := none, text := [~"Hill walk"]}, Final),
    Fresh = mount_search(),
    ?assertEqual({ok, Fresh}, ?Search:handle_info(Reply, Fresh)).

cleared() ->
    S = type_query(~"Lake", mount_search()),
    Cleared = type_query(<<>>, type_query(~"Hill", S)),
    {ok, Final} = ?Search:handle_info(completion(S), Cleared),
    ?assertMatch(#{job := none, text := ~"Enter a title."}, Final).

departure() ->
    Parent = self(),
    {Owner, Watch} = spawn_monitor(fun() ->
        #{job := {Worker, _}} = type_query(~"timeout", mount_search()),
        Parent ! {started, Worker},
        receive stop -> ok end
    end),
    receive {started, Pid} ->
        Ref = monitor(process, Pid),
        exit(Owner, kill),
        receive {'DOWN', Watch, process, Owner, killed} -> ok after 1000 -> error(owner) end,
        receive {'DOWN', Ref, process, Pid, timeout} -> ok after 3000 -> error(worker) end
    after 1000 -> error(missing_worker)
    end.

bad_input() ->
    S = mount_search(),
    [?assertMatch(#{job := none, text := ~"Check the title."}, type_query(Q, S))
        || Q <- [[~"Lake", ~"Hill"], binary:copy(~"x", 321)]],
    Escaped = type_query(~"<tag>", S),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(?Search:render(Escaped)), ~"&lt;tag&gt;")),
    _ = completion(Escaped).

shell_snippets(Names) ->
    Directory = filename:join(code:priv_dir(zev_docs), "docs/snippets"),
    Source = iolist_to_binary([begin
        {ok, Data} = file:read_file(filename:join(Directory, Name)), Data
    end || Name <- Names]),
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Source)),
    %% Shell examples contain several expressions, each terminated by a dot.
    Groups = split_expressions(Tokens, [], []),
    {Value, _} = lists:foldl(fun(Group, {_, Bindings}) ->
        {ok, Expressions} = erl_parse:parse_exprs(Group),
        {value, Result, NextBindings} = erl_eval:exprs(Expressions, Bindings),
        {Result, NextBindings}
    end, {undefined, erl_eval:new_bindings()}, Groups),
    Value.

split_expressions([], [], Acc) -> lists:reverse(Acc);
split_expressions([{dot, _} = Dot | Rest], Current, Acc) ->
    split_expressions(Rest, [], [lists:reverse([Dot | Current]) | Acc]);
split_expressions([Token | Rest], Current, Acc) ->
    split_expressions(Rest, [Token | Current], Acc).

page(App, #{path := Path, title := Title, toc := Toc}) ->
    Response = zev_web:handle(App, zev_web:request(get, Path)),
    ?assertMatch(#{status := 200, headers := #{<<"content-security-policy">> := _}}, Response),
    Body = iolist_to_binary(maps:get(body, Response)),
    ?assertEqual(nomatch, binary:match(Body, <<"{{data.snippets.">>)),
    contains(Body, <<"data-layout=\"docs\"">>),
    contains(Body, iolist_to_binary(zev_view:escape(Title))),
    contains(Body, <<"aria-current=\"page\"">>),
    contains(Body, <<"href=\"", Path/binary, "\"">>),
    ?assertEqual(1, length(binary:matches(Body, <<"<!doctype html>">>))),
    ?assertEqual(1, length(binary:matches(Body, <<"<h1>">>))),
    {match, Ids} = re:run(Body, <<"id=\"([^\"]+)\"">>, [global, {capture, [1], binary}]),
    ?assertEqual(length(Ids), length(lists:usort(Ids))),
    lists:foreach(fun(#{id := Id}) -> contains(Body, <<"id=\"", Id/binary, "\"">>) end, Toc),
    %% Every documentation href and fragment resolves to a real page/heading.
    {match, Links} = re:run(Body, <<"href=\"([^\"]+)\"">>, [global, {capture, [1], binary}]),
    lists:foreach(fun([Href]) -> check_link(App, Path, Href) end, Links).

check_link(App, CurrentPath, <<"#", Id/binary>>) -> check_fragment(App, CurrentPath, Id);
check_link(App, _, <<"/docs/", _/binary>> = Href) ->
    case binary:split(Href, <<"#">>) of
        [Path, Id] -> check_fragment(App, Path, Id);
        [Path] -> ?assertMatch(#{status := 200}, zev_web:handle(App, zev_web:request(get, Path)))
    end;
check_link(_, _, _) -> ok.

check_fragment(App, Path, Id) ->
    #{status := 200, body := Body} = zev_web:handle(App, zev_web:request(get, Path)),
    contains(iolist_to_binary(Body), <<"id=\"", Id/binary, "\"">>).

supabase_journeys(App) ->
    #{body := Main0} = zev_web:handle(App, zev_web:request(get, ~"/docs/supabase")),
    Main = iolist_to_binary(Main0),
    contains(Main, ~"zev new tasknotes --supabase"),
    contains(Main, ~"bin/zev supabase setup"),
    contains(Main, ~"/docs/supabase-existing"),
    [?assertEqual(nomatch, binary:match(Main, Text)) || Text <-
        [~"REVIEWED_COMMIT", ~"git_subdir", ~"package_cli.sh", ~"-module(tasknotes_config)"]],
    #{body := Existing0} = zev_web:handle(App, zev_web:request(get, ~"/docs/supabase-existing")),
    Existing = iolist_to_binary(Existing0),
    contains(Existing, ~"zev new supabase_reference --supabase"),
    contains(Existing, ~"-module(tasknotes_config)"),
    ?assertEqual(nomatch, binary:match(Existing, ~"REVIEWED_COMMIT")),
    {ok, Availability} = file:read_file(filename:join(code:priv_dir(zev_docs),
        "views/supabase/availability.mustache")),
    [contains(Body, string:trim(Availability)) || Body <- [Main, Existing]].

learning_journey(App) ->
    Catalog = zev_docs_catalog:catalog(),
    Chapters = [~"fieldnotes-start", ~"fieldnotes-pages", ~"fieldnotes-live", ~"fieldnotes-forms",
        ~"fieldnotes-records", ~"fieldnotes-sessions", ~"fieldnotes-assets", ~"fieldnotes-release"],
    [#{items := Tutorials}] = [Group || #{label := ~"Tutorials"} = Group <-
        zev_docs_catalog:navigation(~"fieldnotes-start", Catalog)],
    ?assertEqual(Chapters, [maps:get(slug, P) || P <- lists:sublist(Tutorials, 8)]),
    lists:foreach(fun({Previous, Next}) ->
        ?assertMatch(#{next := #{slug := Next}}, zev_docs_catalog:neighbors(Previous, Catalog)),
        ?assertMatch(#{previous := #{slug := Previous}}, zev_docs_catalog:neighbors(Next, Catalog))
    end, lists:zip(lists:droplast(Chapters), tl(Chapters))),
    lists:foreach(fun({Slug, Snippets}) ->
        #{body := Body} = zev_web:handle(App, zev_web:request(get, <<"/docs/", Slug/binary>>)),
        [rendered_snippet(iolist_to_binary(Body), Name ++ ".txt") || Name <- Snippets]
    end, [{~"fieldnotes-start", ["fieldnotes_bootstrap", "hello_page", "test"]},
        {~"fieldnotes-pages", ["team_page", "team_tests", "team_template", "layout_body"]},
        {~"fieldnotes-live", ["fieldnotes_live_generate", "live_greeting"]},
        {~"fieldnotes-forms", ["fieldnotes_forms_app", "form_page", "form_tests"]},
        {~"fieldnotes-records", ["fieldnotes_records_generate", "fieldnotes_records_setup",
            "fieldnotes_shell_find", "fieldnotes_shell_get", "fieldnotes_shell_count",
            "fieldnotes_shell_trace", "fieldnotes_shell_sql", "fieldnotes_shell_edit"]},
        {~"fieldnotes-sessions", ["fieldnotes_sessions_app", "sessions_api", "sessions_tests"]},
        {~"fieldnotes-assets", ["fieldnotes_assets", "page_behavior_page", "page_behavior_script"]},
        {~"fieldnotes-release", ["fieldnotes_release", "fieldnotes_release_config", "fieldnotes_release_start"]}]),
    #{body := Quickstart} = zev_web:handle(App, zev_web:request(get, ~"/docs/getting-started")),
    contains(iolist_to_binary(Quickstart), ~"/docs/fieldnotes-start"),
    ?assertEqual(nomatch, binary:match(iolist_to_binary(Quickstart), ~"git clone")),
    Directory = filename:join(code:priv_dir(zev_docs), "docs/snippets"),
    {ok, Bootstrap} = file:read_file(filename:join(Directory, "fieldnotes_bootstrap.txt")),
    ?assertEqual(~"zev new fieldnotes\ncd fieldnotes\n", Bootstrap),
    #{body := Start0} = zev_web:handle(App, zev_web:request(get, ~"/docs/fieldnotes-start")),
    Start = iolist_to_binary(Start0),
    contains(Start, ~"/docs/installation"),
    [contains(Start, Text) || Text <- [~"zev --version", ~"generated", ~"rebar.config"]],
    [?assertEqual(nomatch, binary:match(Start, Text)) || Text <-
        [~"source-only", ~"checkout --detach", ~"package_cli.sh", ~"fieldnotes_rebar", ~"git_subdir"]].

literal_examples(App) ->
    #{body := Body0} = zev_web:handle(App, zev_web:request(get, <<"/docs/getting-started">>)),
    Body = iolist_to_binary(Body0),
    contains(Body, <<"class=\"code-label\">src/fieldnotes_hello_page.erl">>),
    contains(Body, <<"&lt;h1&gt;Hello, {{data.name}}.&lt;/h1&gt;">>),
    contains(Body, <<"&lt;&lt;&quot;name&quot;&gt;&gt;">>),
    rendered_snippet(Body, "hello_page.txt"),
    ?assertEqual(nomatch, binary:match(Body, <<"@snippet hello_page">>)),
    ?assertEqual(nomatch, binary:match(Body, <<"<h1>Hello,">>)),
    #{body := Sessions0} = zev_web:handle(App, zev_web:request(get, <<"/docs/durable-sessions">>)),
    rendered_snippet(iolist_to_binary(Sessions0), "durable_sessions_app.txt"),
    #{body := Html} = zev_web:handle(App, zev_web:request(get, ~"/docs/html")),
    rendered_snippet(iolist_to_binary(Html), "html_shifts.txt"),
    #{body := Layouts} = zev_web:handle(App, zev_web:request(get, <<"/docs/layouts">>)),
    contains(iolist_to_binary(Layouts), <<"{{{content}}}">>).

rendered_snippet(Body, Name) ->
    Path = filename:join([code:priv_dir(zev_docs), "docs/snippets", Name]),
    {ok, Code} = file:read_file(Path),
    Escaped = binary:replace(zev_view:escape(Code), <<"\n">>, <<"&#10;">>, [global]),
    contains(Body, <<"<code>", Escaped/binary, "</code>">>).

catalog_integrity() ->
    Catalog = zev_docs_catalog:catalog(),
    Slugs = [maps:get(slug, P) || P <- Catalog],
    ?assertEqual(length(Slugs), length(lists:usort(Slugs))),
    Priv = code:priv_dir(zev_docs),
    Snippets = maps:from_list([{filename:rootname(Name, <<".txt">>), true} ||
        {Name, _} <- zev_files:scan(filename:join(Priv, "docs/snippets"))]),
    lists:foreach(fun(#{template := Template} = Page) ->
        Extension = case maps:get(engine, Page, mustache) of markdown -> <<".md">>; mustache -> <<".mustache">> end,
        {ok, Source} = file:read_file(filename:join([Priv, "views", <<Template/binary, Extension/binary>>])),
        case re:run(Source, <<"\\{\\{data\\.snippets\\.([a-zA-Z0-9_]+)\\}\\}">>,
                [global, {capture, [1], binary}]) of
            {match, MustacheNames} -> lists:foreach(fun([Name]) ->
                ?assert(maps:is_key(Name, Snippets)) end, MustacheNames);
            nomatch -> ok
        end,
        case re:run(Source, <<"^@snippet ([a-zA-Z0-9_]+) \\\"[^\\\"]+\\\"(?: terminal)?$">>,
                [global, multiline, {capture, [1], binary}]) of
            {match, DirectiveNames} -> lists:foreach(fun([Name]) ->
                ?assert(maps:is_key(Name, Snippets)) end, DirectiveNames);
            nomatch -> ok
        end,
        %% Primary application instructions must resolve within the site.
        ?assertEqual(nomatch, re:run(Source,
            <<"github.com/hegyessy/zev/blob/[^/]+/docs/(sessions|https-deployment|data-contract|data-layer-walkthrough|release-control|standalone-data-setup|database-maintenance|database-schema-changes)\\.md">>))
    end, Catalog).

asset_prefix() ->
    App = zev:compile(zev_docs, #{port => 0, static => #{prefix => <<"/assets">>}}),
    #{body := Body} = zev_web:handle(App, zev_web:request(get, <<"/">>)),
    contains(iolist_to_binary(Body), <<"href=\"/assets/built/tailwind.css\"">>),
    contains(iolist_to_binary(Body), ~B'src="/assets/docs.js"'),
    ?assertMatch(#{status := 200}, zev_web:handle(App, zev_web:request(get, ~"/assets/docs.js"))),
    ?assertMatch(#{status := 200}, zev_web:handle(App, zev_web:request(get, <<"/assets/built/tailwind.css">>))).

contains(Body, Text) -> ?assertNotEqual(nomatch, binary:match(Body, Text)).

release_cookie_matches_generated_app_test() ->
    Read = fun(App, Path) -> {ok, Bytes} = file:read_file(filename:join(code:priv_dir(App), Path)), Bytes end,
    ?assertEqual(Read(zev_cli, "templates/cookie.sh.tpl"), Read(zev_docs, "docs/snippets/release_control_cookie.txt")).
