-module(zev_cli_supabase_tests).
-include_lib("eunit/include/eunit.hrl").

commands_test() ->
    ?assertEqual({new, "notes", #{supabase => true}},
        zev_cli:parse(["new", "notes", "--supabase"])),
    ?assertEqual({new, "notes", #{supabase => true, local_auth => true, dry_run => true}},
        zev_cli:parse(["new", "notes", "--local-auth", "--supabase", "--dry-run"])),
    ?assertEqual({new, "notes", #{supabase => true, tailwind => true}},
        zev_cli:parse(["new", "notes", "--supabase", "--tailwind"])),
    ?assertEqual({new, "notes", #{supabase => true, tailwind => true, local_auth => true, dry_run => true}},
        zev_cli:parse(["new", "notes", "--tailwind", "--local-auth", "--supabase", "--dry-run"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <-
        [["new", "notes", "--local-auth"], ["new", "notes", "--tailwind", "--local-auth"],
         ["new", "notes", "--supabase", "--supabase"],
         ["new", "notes", "--supabase", "--local-auth", "--local-auth"],
         ["add", "tailwind", "--supabase"], ["server", "--local-auth"]]].

fresh_recipe_test() -> with_directory(fun(Parent) ->
    App = "personal_notes",
    {Root, Base} = zev_cli_scaffold:new(bundle(), Parent, App),
    Plan = zev_cli_supabase:new(bundle(), App, #{}, Base),
    ok = zev_cli_files:apply(Root, Plan, new, true),
    ?assertNot(filelib:is_dir(Root)),
    ok = zev_cli_files:apply(Root, Plan, new, false),
    ?assertNot(filelib:is_file(filename:join(Root, ".env"))),
    ?assertNot(filelib:is_file(filename:join(Root, "src/personal_notes_layout.erl"))),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/personal_notes_config.erl"),
        ~"layout => ~\"layouts/site\"")),
    [?assertNot(filelib:is_file(filename:join(Root, Path))) || Path <-
        ["src/personal_notes_auth.erl", "src/personal_notes_logout.erl", "src/personal_notes_db.erl", "src/personal_notes_accounts.erl", "src/personal_notes_todo.erl",
         "test/personal_notes_test_db.erl", "test/personal_notes_todo_tests.erl"]],
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/personal_notes_todos.erl"),
        ~"zev_tasknotes_todos")),
    ?assertEqual(nomatch, binary:match(read(Root, "src/personal_notes_todos.erl"),
        ~"tasknotes_todos:")),
    ?assertEqual(asset("supabase_schema.txt"), read(Root, "priv/migrations/001_private_todos.sql")),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/personal_notes.erl"),
        ~"zev_supabase_web:require()")),
    ?assertEqual(15, length(dependencies(Root))),
    assert_pins(Root),
    [assert_generated_compiles(Path) || Path <- filelib:wildcard(filename:join(Root, "src/*.erl"))],
    %% A repeat must preserve an edit and reject before creating anything else.
    Source = filename:join(Root, "src/personal_notes.erl"),
    ok = file:write_file(Source, ~"user edit\n"),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, new, false)),
    ?assertEqual(~"user edit\n", read(Root, "src/personal_notes.erl"))
end).

tailwind_recipe_test_() ->
    [{atom_to_list(Mode), fun() -> with_directory(fun(Parent) ->
        App = "styled_notes",
        {Root, Base} = zev_cli_scaffold:new(bundle(), Parent, App),
        Options = #{tailwind => true, local_auth => Mode =:= local},
        Plan = zev_cli_supabase:new(bundle(), App, Options, zev_cli_tailwind:new(bundle(), Base)),
        ok = zev_cli_files:apply(Root, Plan, new, true),
        ?assertNot(filelib:is_dir(Root)),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        assert_pins(Root),
        {ok, Config} = file:consult(filename:join(Root, "rebar.config")),
        {ok, Evaluated} = file:script(filename:join(Root, "rebar.config.script"), [{'CONFIG', Config}]),
        {ok, [Pin]} = file:consult(filename:join([bundle(), "priv", "supabase", "runtime-pin.term"])),
        Tailwind = zev_cli_deps:dependency(zev_tailwind, registry, Pin),
        ?assertEqual(lists:usort([Tailwind | dependencies(Root)]),
            lists:sort(proplists:get_value(deps, Evaluated))),
        ?assertNotEqual(nomatch, binary:match(read(Root, "priv/views/layouts/site.mustache"),
            ~"{{#asset}}built/tailwind.css{{/asset}}")),
        ?assertNotEqual(nomatch, binary:match(read(Root, "assets/tailwind.css"),
            ~"@import \"tailwindcss\" source(none);")),
        ?assertNot(filelib:is_file(filename:join(Root, "priv/static/built/tailwind.css"))),
        [?assertNotEqual(nomatch, binary:match(read(Root, ".gitignore"), Entry)) || Entry <-
            [~"/priv/static/built/tailwind.css", ~"/data/", ~"/secrets/"]],
        {ok, [{application, _, Properties}]} = file:consult(filename:join(Root, "src/styled_notes.app.src")),
        ?assertNot(lists:member(zev_tailwind, proplists:get_value(applications, Properties)))
    end) end} || Mode <- [supabase, local]].

released_tailwind_upgrade_test_() ->
    [{atom_to_list(Mode), fun() -> with_directory(fun(Parent) ->
        Fixture = recipe_fixture(Parent),
        %% Coordinated releases give the recipe and Tailwind hook the same tag.
        write_pin(Fixture, {tag, "v" ++ zev_cli:version()}),
        {Root, Base} = zev_cli_scaffold:new(bundle(), Parent, "upgrade_notes"),
        Plan = zev_cli_supabase:new(Fixture, "upgrade_notes",
            #{tailwind => true, local_auth => Mode =:= local}, zev_cli_tailwind:new(bundle(), Base)),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        {ok, #{deps := Deps}} = zev_cli_deps:inspect(Root),
        Files = maps:from_list([{Name, read(Root, Name)} || Name <-
            ["rebar.config", "rebar.config.script"]]),
        Next = zev_cli_upgrade:rewrite(Files, Deps, "v99.0.0"),
        {ok, #{deps := Updated}} = zev_cli_deps:inspect(Root, Next),
        ?assertEqual(["v99.0.0"], lists:usort([maps:get(tag, D) || D <- Updated])),
        ?assert(lists:any(fun(D) -> maps:get(name, D) =:= zev_tailwind end, Updated)),
        maps:foreach(fun(Name, Bytes) -> ?assertEqual(Bytes, read(Root, Name)) end, Files)
    end) end} || Mode <- [supabase, local]].

local_recipe_test() -> with_directory(fun(Parent) ->
    App = "local_notes",
    {Root, Base} = zev_cli_scaffold:new(bundle(), Parent, App),
    Plan = zev_cli_supabase:new(bundle(), App, #{local_auth => true}, Base),
    ok = zev_cli_files:apply(Root, Plan, new, false),
    [?assert(filelib:is_file(filename:join(Root, "src/local_notes_" ++ Name ++ ".erl"))) ||
        Name <- ["db", "accounts", "password"]],
    ?assertNotEqual(nomatch, binary:match(read(Root, ".gitignore"), ~"/data/\n")),
    ?assertNotEqual(nomatch, binary:match(read(Root, ".env.example"), ~"AUTH_MODE=local")),
    ?assertEqual(nomatch, binary:match(read(Root, ".env.example"), ~"SUPABASE_PUBLISHABLE_KEY")),
    ?assertEqual(17, length(dependencies(Root))),
    assert_pins(Root),
    {ok, Config} = file:consult(filename:join(Root, "rebar.config")),
    Release = proplists:get_value(relx, Config),
    {release, _, Applications} = lists:keyfind(release, 1, Release),
    ?assert(lists:member({zev_sqlite, load}, Applications)),
    ?assertEqual([{apps, [local_notes]}], proplists:get_value(shell, Config)),
    {ok, [{application, local_notes, Properties}]} =
        file:consult(filename:join(Root, "src/local_notes.app.src")),
    ?assertNot(lists:member(zev_sqlite, proplists:get_value(applications, Properties))),
    [assert_generated_compiles(Path) || Path <- filelib:wildcard(filename:join(Root, "src/*.erl"))]
end).

resource_show_template_keeps_recipe_fields_and_url_bindings_test() -> with_directory(fun(Parent) ->
    {Root, Base} = zev_cli_scaffold:new(bundle(), Parent, "template_check"),
    Recipe = zev_cli_supabase:new(bundle(), "template_check", #{}, Base),
    ok = zev_cli_files:apply(Root, Base, new, false),
    {Resource, _} = zev_cli_generate:plan("resource", bundle(), Root, "template_check", "todo",
        #{fields => ["title:text", "completed:boolean"], path => "/todos",
          display => "title", with_delete => true}),
    %% Keep the same detail/security markup. The independent recipe retains
    %% its existing addresses; resources receive URLs from their paths module.
    Path = "priv/views/todo/show.mustache",
    RecipeTemplate = plan_data(Recipe, Path),
    WithResourceUrls = binary:replace(binary:replace(RecipeTemplate,
        ~"{{data.action}}/delete", ~"{{data.delete_url}}", [global]),
        ~"href=\"/todos\"", ~"href=\"{{data.collection_url}}\"", [global]),
    ?assertEqual(WithResourceUrls, plan_data(Resource, Path))
end).

release_pin_test() -> with_directory(fun(Parent) ->
    Fixture = recipe_fixture(Parent),
    Pin = {tag, "v0.1.0-alpha.10"},
    write_pin(Fixture, Pin),
    {Root, Base} = zev_cli_scaffold:new(bundle(), Parent, "release_notes"),
    Plan = zev_cli_supabase:new(Fixture, "release_notes", #{}, Base),
    ok = zev_cli_files:apply(Root, Plan, new, false),
    [?assertMatch({_, "~> 0.1.0-alpha.10"}, Entry) || Entry <- dependencies(Root)],
    ?assertNotEqual(nomatch, binary:match(read(Root, "docs/supabase.md"),
        ~"already has its dependencies")),
    ?assertNotEqual(nomatch, binary:match(read(Root, "README.md"),
        ~"release `v0.1.0-alpha.10`")),
    ?assertEqual(nomatch, binary:match(read(Root, "docs/supabase.md"), ~"@@RUNTIME_PIN@@")),
    [begin
        write_pin(Fixture, Invalid),
        ?assertThrow({cli_error, _}, zev_cli_supabase:new(Fixture, "release_notes", #{}, Base))
    end || Invalid <- [{tag, "v01.0.0"}, {tag, "v1.0.0-alpha.01"}, {tag, "main"},
        {ref, "short"}, {branch, "main"}]]
end).

commit_pin_ending_in_a_newline_test() -> with_directory(fun(Parent) ->
    Fixture = recipe_fixture(Parent),
    {_, Base} = zev_cli_scaffold:new(bundle(), Parent, "release_notes"),
    Commit = lists:duplicate(40, $a),
    write_pin(Fixture, {ref, Commit}),
    ?assertMatch([_ | _], zev_cli_supabase:new(Fixture, "release_notes", #{}, Base)),
    write_pin(Fixture, {ref, Commit ++ "\n"}),
    ?assertThrow({cli_error, _}, zev_cli_supabase:new(Fixture, "release_notes", #{}, Base))
end).

assert_pins(Root) ->
    {ok, [Pin]} = file:consult(filename:join([bundle(), "priv", "supabase", "runtime-pin.term"])),
    [?assertEqual(zev_cli_deps:dependency(Name, registry, Pin), Dep) || {Name, _} = Dep <- dependencies(Root)].
dependencies(Root) ->
    {ok, Config} = file:consult(filename:join(Root, "rebar.config")),
    proplists:get_value(deps, Config).
plan_data(Plan, Path) -> {create, Path, Data, _} = lists:keyfind(Path, 2, Plan), iolist_to_binary(Data).
asset(Name) -> zev_cli_files:read(filename:join([bundle(), "priv", "supabase", Name])).
recipe_fixture(Parent) ->
    Fixture = filename:join(Parent, "fixture"),
    Directory = filename:join([Fixture, "priv", "supabase"]),
    ok = filelib:ensure_dir(filename:join(Directory, "placeholder")),
    {ok, Names} = file:list_dir(filename:join([bundle(), "priv", "supabase"])),
    [ok = file:write_file(filename:join(Directory, Name), asset(Name)) || Name <- Names],
    Fixture.
write_pin(Bundle, Pin) ->
    file:write_file(filename:join([Bundle, "priv", "supabase", "runtime-pin.term"]),
        io_lib:format("~tp.~n", [Pin])).
read(Root, Path) -> zev_cli_files:read(filename:join(Root, Path)).
bundle() -> filename:dirname(filename:dirname(filename:absname(?FILE))).
with_directory(Fun) ->
    Parent = filename:join("/tmp", "zev-supabase-unit-" ++
        integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Parent),
    try Fun(Parent) after file:del_dir_r(Parent) end.

assert_generated_compiles(Path) ->
    {ok, _, _, Warnings} = compile:file(Path, [binary, return_errors, return_warnings]),
    %% Standalone CLI tests have no runtime libraries; installed-app checks do.
    Unexpected = [Warning || {_, Entries} <- Warnings, Warning <- Entries,
        not missing_runtime_behaviour(element(3, Warning))],
    ?assertEqual([], Unexpected).

missing_runtime_behaviour({undefined_behaviour, Behaviour}) ->
    lists:member(Behaviour, [zev_app, zev_page, zev_model]) andalso code:which(Behaviour) =:= non_existing;
missing_runtime_behaviour(_) -> false.
