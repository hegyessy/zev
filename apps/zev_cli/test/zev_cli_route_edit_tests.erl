-module(zev_cli_route_edit_tests).
-include_lib("eunit/include/eunit.hrl").

uninspectable_routes_require_manual_registration_test() ->
    Bodies = [
        "[{get, <<\"/old\">>, handler}] ++ extra:routes()",
        "[{get, paths:about(), handler}]",
        ~S|[zev:get(paths:about(), ~"about")]|,
        ~S|[zev:get(Path, ~"about", #{})]|,
        ~S|[zev:get(~"/about")]|,
        ~S|[zev:get(~"/about", ~"about", #{}, [])]|,
        ~S|[other:get(~"/about", ~"about")]|,
        ~S|[zev:post(paths:about(), fun save/1)]|,
        ~S|[zev:post(~"/about")]|,
        ~S|[zev:post(~"/about", [], fun save/1)]|,
        ~S|[other:post(~"/about", fun save/1)]|,
        "Method = get, [{Method, <<\"/about\">>, handler}]",
        "[Route || Route <- extra:routes()]",
        "[extra:route()]",
        "[{get, <<\"/old\">>, handler}, extra:route()]"
    ],
    [with_project(fun(Root) ->
        Source = iolist_to_binary(["-module(route_edit_fixture).\nroutes() -> ", Body, ".\n"]),
        ok = write(Root, "src/route_edit_fixture.erl", Source),
        try zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{}) of
            _ -> error(expected_manual_registration)
        catch throw:{cli_error, Message} ->
            ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Message), ~"--no-route"))
        end,
        ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/route_edit_fixture_about_page.erl"))),
        {Manual, _} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{no_route => true}),
        ok = zev_cli_files:apply(Root, Manual, existing, false),
        ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl"))
    end) || Body <- Bodies].

group_only_route_requires_manual_registration_even_on_collision_test() -> with_project(fun(Root) ->
    Source = ~"-module(route_edit_fixture).\nroutes() -> zev_web:group([], [{get, <<\"/about\">>, handler}]).\n",
    ok = write(Root, "src/route_edit_fixture.erl", Source),
    try zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{}) of
        _ -> error(expected_manual_registration)
    catch throw:{cli_error, Message} ->
        ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Message), ~"--no-route"))
    end,
    ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl")),
    ?assertNot(filelib:is_file(filename:join(Root, "src/route_edit_fixture_about_page.erl")))
end).

route_helpers_mix_with_tuples_without_evaluating_data_test() -> with_project(fun(Root) ->
    Source = ~"""
    -module(route_edit_fixture).
    routes() ->
        [zev:get(~"/", ~"home", #{jobs => work_history()}),
         zev:get(~"/rsvp", ~"rsvp"),
         zev:get(~"/people/:id", ~"person", fun person/1),
         zev:get(~"/health", fun health/1),
         zev:post(~"/notes", fun save/1),
         {post, ~"/rsvp", fun register/1}].
    work_history() -> error(must_not_evaluate).
    """,
    File = "src/route_edit_fixture.erl",
    ok = write(Root, File, Source),
    [?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root,
        "route_edit_fixture", "duplicate", #{path => Path})) ||
        Path <- ["/", "/rsvp", "/people/:name", "/health"]],
    ?assertThrow({cli_error, _}, zev_cli_scaffold:check_routes(Root, "route_edit_fixture",
        [{"POST", "/notes", ~S|{post, ~"/notes", fun other/1}|}])),
    ?assertEqual(Source, read(Root, File)),
    %% The existing POST still permits a GET at the same path.
    {Plan, Route} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "notes",
        #{template_only => true}),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Expected = binary:replace(Source, ~"[zev:get", <<"[", Route/binary, ", zev:get">>),
    ?assertEqual(Expected, read(Root, File))
end).

literal_routes_keep_opaque_middleware_and_handlers_test() -> with_project(fun(Root) ->
    Source = ~"""
    -module(route_edit_fixture).
    routes() ->
        [{get, ~"/members/:id", middleware(), handler()},
         {post, ~"/members", fun route_edit_fixture:create/1}].
    middleware() -> erlang:error(must_not_evaluate).
    handler() -> erlang:error(must_not_evaluate).
    """,
    ok = write(Root, "src/route_edit_fixture.erl", Source),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "duplicate",
        #{path => "/members/:name"})),
    {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{}),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Updated = read(Root, "src/route_edit_fixture.erl"),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"middleware(), handler()")),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"fun route_edit_fixture:create/1"))
end).

pending_resource_helpers_are_inserted_as_one_batch_test() -> with_project(fun(Root) ->
    Module = "route_edit_fixture_todo_paths",
    Helper = helper_source(Module, "~\"/todos\"", standard_patterns()),
    Routes = [{"GET", "/todos", helper_route(Module, "index")},
        {"GET", "/todos/:id", helper_route(Module, "show")}],
    Files = [zev_cli_scaffold:create("src/" ++ Module ++ ".erl", Helper)],
    ?assertNot(filelib:is_file(filename:join(Root, "src/" ++ Module ++ ".erl"))),
    Plan = zev_cli_scaffold:register(Root, "route_edit_fixture", Files, Routes, true),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    %% Later generation reads the installed helper rather than requiring a
    %% loaded application or a zev_router dependency in the standalone CLI.
    {Page, _} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{}),
    ok = zev_cli_files:apply(Root, Page, existing, false),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "duplicate",
        #{path => "/todos/:name"})),
    %% A second resource has its own pending helper and shares the route list.
    Other = "route_edit_fixture_book_paths",
    Second = zev_cli_scaffold:register(Root, "route_edit_fixture",
        [zev_cli_scaffold:create("src/" ++ Other ++ ".erl",
            helper_source(Other, "~\"/books\"", standard_patterns()))],
        [{"GET", "/books", helper_route(Other, "index")},
         {"GET", "/books/:id", helper_route(Other, "show")}], true),
    ok = zev_cli_files:apply(Root, Second, existing, false),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "book",
        #{path => "/books/:name"})),
    Before = read(Root, "src/route_edit_fixture.erl"),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Second, existing, false)),
    ?assertEqual(Before, read(Root, "src/route_edit_fixture.erl")),
    ?assertEqual(Helper, read(Root, "src/" ++ Module ++ ".erl"))
end).

renamed_resource_collection_controls_collision_checks_test() -> with_project(fun(Root) ->
    Module = "route_edit_fixture_todo_paths",
    ok = write(Root, "src/" ++ Module ++ ".erl",
        helper_source(Module, "~\"/work\"", standard_patterns())),
    Source = iolist_to_binary(["-module(route_edit_fixture).\nroutes() -> [",
        helper_route(Module, "show"), "].\n"]),
    ok = write(Root, "src/route_edit_fixture.erl", Source),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "duplicate",
        #{path => "/work/:name"})),
    {OldCollection, _} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "old",
        #{path => "/todos/:name"}),
    ok = zev_cli_files:apply(Root, OldCollection, existing, false),
    %% Method remains part of a collision, even for resolved helper patterns.
    Post = <<"{post, ~\"/work/:other\", handler}">>,
    PostPlan = zev_cli_scaffold:register(Root, "route_edit_fixture", [],
        [{"POST", "/work/:other", Post}], true),
    ok = zev_cli_files:apply(Root, PostPlan, existing, false)
end).

root_collection_prefix_is_normalized_test() -> with_project(fun(Root) ->
    Module = "route_edit_fixture_todo_paths",
    ok = write(Root, "src/" ++ Module ++ ".erl",
        helper_source(Module, "~\"/\"", standard_patterns())),
    Source = iolist_to_binary(["-module(route_edit_fixture).\nroutes() -> [",
        helper_route(Module, "new"), "].\n"]),
    ok = write(Root, "src/route_edit_fixture.erl", Source),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "duplicate",
        #{path => "/new"})),
    {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{}),
    ok = zev_cli_files:apply(Root, Plan, existing, false)
end).

candidate_routes_are_checked_against_one_another_test() -> with_project(fun(Root) ->
    Source = read(Root, "src/route_edit_fixture.erl"),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:register(Root, "route_edit_fixture", [],
        [{"GET", "/todos/:id", <<"{get, ~\"/todos/:id\", handler}">>},
         {"GET", "/todos/:name", <<"{get, ~\"/todos/:name\", handler}">>}], true)),
    ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl"))
end).

edited_or_missing_resource_helpers_fail_closed_test() ->
    Module = "route_edit_fixture_todo_paths",
    Cases = [
        missing,
        helper_source("different_module", "~\"/todos\"", standard_patterns()),
        helper_source(Module, "computed()", standard_patterns()),
        helper_source(Module, "~\"/todos/:tenant\"", standard_patterns()),
        helper_source(Module, "~\"/todos/\"", standard_patterns()),
        helper_source(Module, "~\"/todos\"", "pattern(_) -> collection()."),
        helper_source(Module, "~\"/todos\"", "pattern(index) -> collection()."),
        helper_source(Module, "~\"/todos\"",
            "pattern(show) -> collection(); pattern(show) -> collection()."),
        helper_source(Module, "~\"/todos\"",
            "pattern(show) when true -> collection()."),
        helper_source(Module, "~\"/todos\"",
            "pattern(show) -> computed()."),
        helper_source(Module, "~\"/todos\"",
            "pattern(show) -> zev_router:prefix(collection(), suffix())."),
        helper_source(Module, "~\"/todos\"",
            "pattern(show) -> zev_router:prefix(collection(), ~\"//:id\")."),
        helper_source(Module, "~\"/todos\"",
            "pattern(show) -> zev_router:prefix(collection(), ~\"/:id/:id\")."),
        %% Unknown clauses can intercept a selected action. They cannot be
        %% ignored just because another clause looks generated.
        helper_source(Module, "~\"/todos\"",
            "pattern(_) -> computed(); pattern(show) -> collection().")
    ],
    [with_project(fun(Root) ->
        case Helper of missing -> ok; _ -> ok = write(Root, "src/" ++ Module ++ ".erl", Helper) end,
        Source = iolist_to_binary(["-module(route_edit_fixture).\nroutes() -> [",
            helper_route(Module, "show"), "].\n"]),
        ok = write(Root, "src/route_edit_fixture.erl", Source),
        assert_manual_page(Root, Source)
    end) || Helper <- Cases].

resource_helper_source_is_never_executed_test() -> with_project(fun(Root) ->
    Module = "route_edit_fixture_todo_paths",
    Marker = filename:join(Root, "executed"),
    Write = io_lib:format("file:write_file(~p, <<\"executed\">>)", [Marker]),
    Sources = [helper_source(Module, [Write, ", ~\"/todos\""], standard_patterns()),
        helper_source(Module, "~\"/todos\"", ["pattern(show) -> ", Write, ", collection()."]),
        helper_source(Module, "~\"/todos\"", ["pattern(show) -> ", Write, "."])],
    Source = iolist_to_binary(["-module(route_edit_fixture).\nroutes() -> [",
        helper_route(Module, "show"), "].\n"]),
    ok = write(Root, "src/route_edit_fixture.erl", Source),
    [begin
        ok = write(Root, "src/" ++ Module ++ ".erl", Helper),
        assert_manual_page(Root, Source),
        ?assertNot(filelib:is_file(Marker))
    end || Helper <- Sources],
    {Manual, _} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{no_route => true}),
    ok = zev_cli_files:apply(Root, Manual, existing, false),
    ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl")),
    ?assertNot(filelib:is_file(Marker))
end).

helper_source(Module, Collection, Patterns) ->
    iolist_to_binary(["-module(", Module, ").\ncollection() -> ", Collection, ".\n", Patterns, "\n"]).

standard_patterns() ->
    "pattern(index) -> collection();\n"
    "pattern(new) -> zev_router:prefix(collection(), ~\"/new\");\n"
    "pattern(show) -> zev_router:prefix(collection(), ~\"/:id\");\n"
    "pattern(edit) -> zev_router:prefix(collection(), ~\"/:id/edit\");\n"
    "pattern(delete) -> zev_router:prefix(collection(), ~\"/:id/delete\").".

helper_route(Module, Action) ->
    iolist_to_binary(["{get, ", Module, ":pattern(", Action, "), handler}"]).

assert_manual_page(Root, Source) ->
    try zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{}) of
        _ -> error(expected_manual_registration)
    catch throw:{cli_error, Message} ->
        ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Message), ~"--no-route"))
    end,
    ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl")),
    ?assertNot(filelib:is_file(filename:join(Root, "src/route_edit_fixture_about_page.erl"))).

second_resource_preserves_grouped_routes_and_database_test() -> with_project(fun(Root) ->
    First = #{fields => ["title:text"], path => "/todos"},
    {Initial, _} = zev_cli_generate:plan("resource", bundle(), Root, "route_edit_fixture", "todo", First),
    ok = zev_cli_files:apply(Root, Initial, existing, false),
    Source = binary:replace(read(Root, "src/route_edit_fixture.erl"),
        ~"fun route_edit_fixture_db:assign/2]", ~"fun route_edit_fixture_db:assign/2, fun guard:check/2]"),
    ok = write(Root, "src/route_edit_fixture.erl", Source),
    Database = read(Root, "src/route_edit_fixture_db.erl"),
    Second = #{fields => ["title:text"], path => "/books"},
    {Plan, Instructions} = zev_cli_generate:plan("resource", bundle(), Root,
        "route_edit_fixture", "book", Second),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"bin/zev db status --offline")),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"bin/zev db setup --offline")),
    ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl")),
    ?assertNot(filelib:is_file(filename:join(Root, "src/route_edit_fixture_book.erl"))),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertNot(filelib:is_file(filename:join(Root, "src/route_edit_fixture_book.erl"))),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Updated = read(Root, "src/route_edit_fixture.erl"),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"fun guard:check/2], route_edit_fixture_todo_page:routes() ++ route_edit_fixture_book_page:routes())")),
    Schema = read(Root, "src/route_edit_fixture_db.erl"),
    ?assertNotEqual(Database, Schema),
    ?assertNotEqual(nomatch, binary:match(Schema, ~"route_edit_fixture_book")),
    ?assertNotEqual(nomatch, binary:match(Schema, ~"route_edit_fixture_todo")),
    {PagePlan, _} = zev_cli_scaffold:page(bundle(), Root, "route_edit_fixture", "about", #{}),
    ok = zev_cli_files:apply(Root, PagePlan, existing, false),
    WithPage = read(Root, "src/route_edit_fixture.erl"),
    ?assertNotEqual(nomatch, binary:match(WithPage, ~"zev_view:page(route_edit_fixture_about_page)")),
    [_, Protected] = binary:split(Updated, ~"zev_web:group("),
    ?assertEqual(Protected, lists:last(binary:split(WithPage, ~"zev_web:group("))),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "route_edit_fixture", "duplicate", Second#{path => "/todos"}))
end).

nested_and_ambiguous_groups_refuse_without_writes_test() ->
    Bodies = ["zev_web:group([auth], zev_web:group([other], []))",
        "zev_web:group([auth], []) ++ zev_web:group([other], [])"],
    [with_project(fun(Root) ->
        Source = iolist_to_binary(["-module(route_edit_fixture).\nroutes() -> ", Body, ".\n"]),
        ok = write(Root, "src/route_edit_fixture.erl", Source),
        ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
            "route_edit_fixture", "book", #{fields => ["title:text"], path => "/books"})),
        ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/route_edit_fixture_db.erl")))
    end) || Body <- Bodies].

custom_group_middleware_requires_manual_placement_test() ->
    Cases = ["[fun guard:check/2]", "[zev:browser(), fun guard:check/2]",
        "[fun route_edit_fixture_db:assign/2]"],
    [with_project(fun(Root) ->
        Source = iolist_to_binary(["-module(route_edit_fixture).\nroutes() -> zev_web:group(",
            Middleware, ", []).\n"]),
        ok = write(Root, "src/route_edit_fixture.erl", Source),
        ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
            "route_edit_fixture", "book", #{fields => ["title:text"], path => "/books", manual_setup => true})),
        ?assertEqual(Source, read(Root, "src/route_edit_fixture.erl")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/route_edit_fixture_book.erl")))
    end) || Middleware <- Cases].

bundle() -> filename:dirname(code:priv_dir(zev_cli)).
read(Root, Path) -> zev_cli_files:read(filename:join(Root, Path)).
write(Root, Path, Data) -> file:write_file(filename:join(Root, Path), Data).
with_project(Fun) ->
    Parent = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-route-edit-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Parent),
    try
        {Root, Plan} = zev_cli_scaffold:new(bundle(), Parent, "route_edit_fixture"),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        Fun(Root)
    after file:del_dir_r(Parent) end.
