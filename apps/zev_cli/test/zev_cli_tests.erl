-module(zev_cli_tests).
-include_lib("eunit/include/eunit.hrl").

minimal_project_test() -> with_dir(fun(Dir) ->
    Args = ["new", "small_site", "--minimal"],
    ?assertEqual({new, "small_site", #{minimal => true}}, zev_cli:parse(Args)),
    ?assertEqual({new, "small_site", #{minimal => true, skills => codex}},
        zev_cli:parse(Args ++ ["--skills", "codex"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args ++ [Flag])) ||
        Flag <- ["--minimal", "--supabase", "--local-auth"]],
    {ok, Cwd} = file:get_cwd(),
    try
        ok = file:set_cwd(Dir),
        0 = zev_cli:run(Args ++ ["--dry-run"], bundle()),
        ?assertNot(filelib:is_dir("small_site")),
        0 = zev_cli:run(Args, bundle()),
        ?assertEqual(["small_site/src/small_site.erl"], filelib:wildcard("small_site/src/*.erl")),
        [?assertNot(filelib:is_file(filename:join("small_site", Path))) ||
            Path <- ["Dockerfile", ".dockerignore", ".agents", ".claude"]],
        ?assert(filelib:is_file("small_site/priv/views/404.mustache")),
        ?assert(filelib:is_file("small_site/config/vm.args")),
        0 = zev_cli:run(["new", "small_styled", "--minimal", "--tailwind"], bundle()),
        ?assertNotEqual(nomatch, binary:match(read("small_styled", "priv/views/layouts/site.mustache"),
            ~"{{#asset}}built/tailwind.css{{/asset}}"))
    after file:set_cwd(Cwd) end
end).

release_cookie(Dir, Script) ->
    Home = filename:join(Dir, "service home"), Cookie = filename:join(Home, ".erlang.cookie"),
    ok = file:make_dir(Home),
    Run = fun() -> os:cmd("HOME='" ++ Home ++ "' /bin/sh -e '" ++ Script ++ "' 2>&1; printf $?") end,
    ?assertEqual("0", Run()),
    {ok, First} = file:read_file(Cookie), {ok, Info} = file:read_file_info(Cookie),
    ?assertMatch({match, _}, re:run(First, ~"\\A[0-9a-f]{64}\\z")),
    ?assertEqual(8#400, element(8, Info) band 8#777),
    ?assertEqual({ok, [".erlang.cookie"]}, file:list_dir(Home)),
    ?assertEqual("0", Run()), ?assertEqual({ok, First}, file:read_file(Cookie)),
    ok = file:delete(Cookie), ?assertEqual("0", Run()),
    ?assertNotEqual({ok, First}, file:read_file(Cookie)),
    ok = file:delete(Cookie), ok = file:change_mode(Home, 8#500),
    ?assertNotEqual(nomatch, string:find(Run(), "home folder it can write to")),
    ok = file:change_mode(Home, 8#700).

skills_commands_test() ->
    ?assertEqual({new, "shop", #{}}, zev_cli:parse(["new", "shop"])),
    lists:foreach(fun(Target) ->
        ?assertEqual({new, "shop", #{skills => Target}},
            zev_cli:parse(["new", "shop", "--skills", atom_to_list(Target)]))
    end, [codex, claude, both, none]),
    lists:foreach(fun(Action) ->
        ?assertEqual({skills, Action, #{}}, zev_cli:parse(["skills", atom_to_list(Action)])),
        ?assertEqual({skills, Action, #{skills => codex, dry_run => true}},
            zev_cli:parse(["skills", atom_to_list(Action), "--skills", "codex", "--dry-run"]))
    end, [install, update, remove]),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <-
        [["skills"], ["skills", "add"], ["skills", "install", "--skills", "none"],
         ["skills", "update", "--force"], ["skills", "remove", "--skills"],
         ["new", "shop", "--skills", "all"],
         ["new", "shop", "--skills", "codex", "--skills", "claude"]]].

maintenance_commands_test() ->
    ?assertEqual(doctor, zev_cli:parse(["doctor"])),
    ?assertEqual({upgrade, #{}}, zev_cli:parse(["upgrade"])),
    ?assertEqual({upgrade, #{dry_run => true}}, zev_cli:parse(["upgrade", "--dry-run"])),
    [?assertEqual({upgrade, #{target => Target, dry_run => true}}, zev_cli:parse(Args)) ||
        Target <- ["0.1.0-alpha.9", "v0.1.0-alpha.9"],
        Args <- [["upgrade", Target, "--dry-run"], ["upgrade", "--dry-run", Target]]],
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <-
        [["doctor", "--dry-run"], ["upgrade", "--all"], ["upgrade", "--version"],
         ["upgrade", "--dry-run", "--dry-run"], ["upgrade", "0.1.0", "0.2.0"]]],
    {ok, [{application, zev_cli, Props}]} = file:consult(filename:join(bundle(), "src/zev_cli.app.src")),
    ?assertEqual(proplists:get_value(vsn, Props), zev_cli:version()).

commands_test() ->
    ?assertEqual(routes, zev_cli:parse(["routes"])),
    ?assertThrow({cli_error, _}, zev_cli:parse(["routes", "--unknown"])),
    %% Errors name the option, so a CLI older than a documented flag is evident.
    Message = fun(Args) ->
        try zev_cli:parse(Args) catch throw:{cli_error, M} -> unicode:characters_to_binary(M) end
    end,
    ?assertEqual(<<"Unknown option or missing value: --colour. Run zev help.">>,
        Message(["new", "demo", "--colour"])),
    ?assertEqual(<<"Unknown option or missing value: --port. Run zev help.">>, Message(["server", "--port"])),
    ?assertEqual(<<"Option --no-route is repeated or not supported by this command. Run zev help.">>,
        Message(["new", "demo", "--no-route"])),
    ?assertEqual(<<"Option --dry-run is repeated or not supported by this command. Run zev help.">>,
        Message(["new", "demo", "--dry-run", "--dry-run"])),
    ?assertEqual({db, restore, #{backup => "backup folder", into => "new data", offline => true}},
        zev_cli:parse(["db", "restore", "backup folder", "--into", "new data", "--offline"])),
    ?assertEqual({db, seed, #{release => "/app/bin/app", config => "/app/config", offline => true}},
        zev_cli:parse(["db", "seed", "--release", "/app/bin/app", "--config", "/app/config", "--offline"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(A)) || A <-
        [["db", "restore", "backup"], ["db", "backup", "--offline"],
         ["db", "seed", "--into", "data"], ["db", "drop"],
         ["db", "status", "--release"], ["db", "seed", "--offline", "--offline"]]],
    ?assertEqual({page, "members/show", #{path => "/members/:id", dry_run => true}},
        zev_cli:parse(["g", "page", "members/show", "--path", "/members/:id", "--dry-run"])),
    ?assertEqual({page, "members/show", #{script => true}},
        zev_cli:parse(["g", "page", "members/show", "--script"])),
    ?assertEqual({page, "about", #{template_only => true, no_route => true}},
        zev_cli:parse(["generate", "page", "about", "--template-only", "--no-route"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <- [
        ["g", "page", "about", "--template-only", "--template-only"],
        ["g", "page", "about", "--template-only", "--script"],
        ["g", "page", "about", "--script", "--template-only"],
        ["new", "demo", "--template-only"],
        ["g", "template", "about", "--template-only"]]],
    ?assertThrow({cli_error, _}, zev_cli:parse(["g", "page", "show", "--script", "--script"])),
    ?assertThrow({cli_error, _}, zev_cli:parse(["new", "demo", "--script"])),
    ?assertEqual({server, #{port => "4000"}}, zev_cli:parse(["server", "--port", "4000"])),
    ?assertEqual({server, #{no_browser_reload => true}}, zev_cli:parse(["server", "--no-browser-reload"])),
    ?assertEqual({server, #{port => "0", no_shell => true}},
        zev_cli:parse(["server", "--no-shell", "--port", "0"])),
    ?assertEqual({server, #{}}, zev_cli:parse(["console"])),
    ?assertEqual({server, #{no_reload => true}}, zev_cli:parse(["server", "--no-reload"])),
    ?assertEqual({rebar, ["as", "prod", "release"]}, zev_cli:parse(["release"])),
    lists:foreach(fun(Args) -> ?assertThrow({cli_error, _}, zev_cli:parse(Args)) end,
        [["server", "--port", "0"], ["server", "--port", "-1"],
         ["server", "--no-shell", "--no-shell"], ["server", "--port", "4000oops"],
         ["server", "--no-reload", "--no-reload"], ["server", "--port", "65536"], ["server", "--port"],
         ["new", "shop", "--force"], ["test", ";echo nope"],
         ["new", "shop", "--dry-run", "--dry-run"]]).

tailwind_commands_test() ->
    ?assertEqual({new, "shop", #{tailwind => true, dry_run => true}},
        zev_cli:parse(["new", "shop", "--tailwind", "--dry-run"])),
    ?assertEqual({add_tailwind, #{dry_run => true}},
        zev_cli:parse(["add", "tailwind", "--dry-run"])),
    ?assertEqual({add_tailwind, #{preflight => true}}, zev_cli:parse(["add", "tailwind", "--preflight"])),
    ?assertEqual({add_tailwind, #{preflight => false, dry_run => true}},
        zev_cli:parse(["add", "tailwind", "--no-preflight", "--dry-run"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <-
        [["add", "tailwind", "--preflight", "--no-preflight"],
         ["add", "tailwind", "--no-preflight", "--preflight"],
         ["add", "tailwind", "--preflight", "--preflight"],
         ["add", "tailwind", "--no-preflight", "--no-preflight"],
         ["new", "shop", "--preflight"], ["new", "shop", "--tailwind", "--no-preflight"],
         ["add", "unknown"], ["add", "tailwind", "--tailwind"], ["new", "shop", "--tailwind", "--tailwind"]]].

tailwind_plan_test() -> with_dir(fun(Dir) ->
    {Root, Base} = zev_cli_scaffold:new(bundle(), Dir, "cli_example"),
    Plan = zev_cli_tailwind:new(bundle(), Base),
    ok = zev_cli_files:apply(Root, Plan, new, true),
    ?assertNot(filelib:is_dir(Root)),
    ok = zev_cli_files:apply(Root, Plan, new, false),
    ?assertNotEqual(nomatch, binary:match(read(Root, ".gitignore"), <<"/priv/static/built/tailwind.css">>)),
    ?assertNotEqual(nomatch, binary:match(read(Root, "priv/views/layouts/site.mustache"), ~"{{#asset}}built/tailwind.css{{/asset}}")),
    ?assertNot(filelib:is_file(filename:join(Root, "priv/static/built/tailwind.css"))),
    ?assertNotEqual(nomatch, binary:match(read(Root, "assets/tailwind.css"),
        <<"@import \"tailwindcss\" source(none);">>)),
    ?assertEqual(nomatch, binary:match(read(Root, "assets/tailwind.css"), <<"theme.css">>)),
    ?assertEqual(nomatch, binary:match(read(Root, "priv/static/site.css"), <<"font-family">>)),
    {ok, [_]} = file:consult(filename:join(Root, "tailwind.config")),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root,
        zev_cli_tailwind:add(bundle(), Root, Root), existing, false))
end).

tailwind_existing_project_test() -> with_project(fun(Root) ->
    LayoutPath = filename:join(Root, "priv/views/layouts/site.mustache"),
    OldLayout = binary:replace(read(Root, "priv/views/layouts/site.mustache"),
        ~"{{#asset}}site.css{{/asset}}", ~"{{assets.prefix}}/site.css"),
    ok = file:write_file(LayoutPath, OldLayout),
    OldCSS = read(Root, "priv/static/site.css"),
    Plan = zev_cli_tailwind:add(bundle(), Root, Root),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(OldLayout, read(Root, "priv/views/layouts/site.mustache")),
    ok = file:write_file(filename:join(Root, "assets-conflict"), <<>>),
    %% Pre-existing config blocks the whole setup, including layout/ignore edits.
    ok = file:write_file(filename:join(Root, "rebar.config.script"), <<"CONFIG.">>),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertNot(filelib:is_file(filename:join(Root, "tailwind.config"))),
    ?assertEqual(OldLayout, read(Root, "priv/views/layouts/site.mustache")),
    ok = file:delete(filename:join(Root, "rebar.config.script")),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(OldCSS, read(Root, "priv/static/site.css")),
    Layout = read(Root, "priv/views/layouts/site.mustache"),
    %% Existing apps may still use a renderer without the checked asset section.
    ?assertNotEqual(nomatch, binary:match(Layout,
        ~"href=\"{{assets.prefix}}/built/tailwind.css\"")),
    ?assertEqual(nomatch, binary:match(Layout, ~"{{#asset}}")),
    ?assertNotEqual(nomatch, binary:match(read(Root, "assets/tailwind.css"), <<"theme.css">>))
end).

tailwind_existing_preflight_test() -> with_project(fun(Root) ->
    OldCSS = read(Root, "priv/static/site.css"),
    Plan = zev_cli_tailwind:add(bundle(), Root, Root, true),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(OldCSS, read(Root, "priv/static/site.css")),
    ?assertNotEqual(nomatch, binary:match(read(Root, "assets/tailwind.css"),
        <<"@import \"tailwindcss\" source(none);">>)),
    ?assertNotEqual(nomatch, binary:match(read(Root, "assets/tailwind.css"),
        <<"@import \"../priv/static/site.css\" layer(components);">>))
end).

replacement_rollback_test() -> with_project(fun(Root) ->
    Old = read(Root, ".gitignore"),
    Plan = [{replace, ".gitignore", Old, <<"changed">>},
        {create, "failure.txt", invalid_iodata, 8#644}],
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(Old, read(Root, ".gitignore"))
end).

names_test() ->
    lists:foreach(fun(Name) -> ?assertThrow({cli_error, _}, zev_cli_scaffold:app_name(Name)) end,
        ["", "../escape", "Shop", "shop-name", "end", "receive", "zev", "zev_docs",
         "cowboy", "ranch", "lists", "erlang", "stdlib", lists:duplicate(65, $a)]),
    ?assertEqual(ok, zev_cli_scaffold:app_name("cli_example_123")).

%% A script that does not trim another command's output passes a final newline
%% on. Such a name would become part of a file name and of the app module.
name_ending_in_a_newline_test() -> with_project(fun(Root) ->
    ?assertThrow({cli_error, _}, zev_cli_scaffold:new(bundle(), filename:dirname(Root), "other_app\n")),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:existing_app_name("cli_example\n")),
    Source = read(Root, "src/cli_example.erl"),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "about\n", #{})),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "members/show\n", #{})),
    ?assertEqual(Source, read(Root, "src/cli_example.erl"))
end).

route_path_ending_in_a_newline_test() -> with_project(fun(Root) ->
    [?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{path => Path})) ||
        Path <- ["/about\n", "/members/:id\n", "/a.b-c\n"]],
    ?assertEqual(ok, zev_cli_scaffold:route_path("/a.b-c/:id"))
end).

dispatch_test() -> with_project(fun(Root) ->
    {ok, Cwd} = file:get_cwd(),
    Path = os:getenv("PATH"),
    Script = filename:join(Root, "rebar3"),
    ok = file:write_file(Script, ~"#!/bin/sh\nprintf '%s\\n' \"$PORT\" \"$@\" > invoked\nexit 17\n"),
    ok = file:change_mode(Script, 8#755),
    try
        ok = file:set_cwd(filename:join(Root, "src")),
        true = os:putenv("PATH", Root ++ ":" ++ Path),
        ?assertEqual(17, zev_cli:run(["server", "--port", "4321"], bundle())),
        ?assertMatch(<<"4321\nshell\n--apps\nzev\n--eval\n", _/binary>>, read(Root, "invoked")),
        ?assertEqual(17, zev_cli:run(["release"], bundle())),
        ?assertMatch([_, ~"as", ~"prod", ~"release", <<>>], binary:split(read(Root, "invoked"), ~"\n", [global]))
    after
        ok = file:set_cwd(Cwd),
        true = os:putenv("PATH", Path)
    end
end).

new_project_and_preview_test() ->
    with_dir(fun(Dir) ->
        {Root, Plan} = zev_cli_scaffold:new(bundle(), Dir, "cli_example"),
        ok = zev_cli_files:apply(Root, Plan, new, true),
        ?assertNot(filelib:is_dir(Root)),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        ?assertEqual(<<"cli_example\n">>, read(Root, ".zev")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_layout.erl"))),
        {ok, Config} = file:consult(filename:join(Root, "rebar.config")),
        Relx = proplists:get_value(relx, Config),
        ?assertEqual("config/vm.args", proplists:get_value(vm_args, Relx)),
        VMArgs = read(Root, "config/vm.args"),
        ?assertNotEqual(nomatch, binary:match(VMArgs, <<"-sname cli_example@localhost\n">>)),
        ?assertNotEqual(nomatch, binary:match(VMArgs, <<"-kernel inet_dist_use_interface {127,0,0,1}\n">>)),
        ?assertEqual(nomatch, re:run(VMArgs, ~"^-setcookie", [multiline])),
        ?assertEqual([{copy, "config/cookie.sh", "bin/hooks/cookie.sh"}], proplists:get_value(overlay, Relx)),
        ?assertEqual([{pre_start, [{custom, "hooks/cookie.sh"}]}],
            proplists:get_value(extended_start_script_hooks, Relx)),
        release_cookie(Dir, filename:join(Root, "config/cookie.sh")),
        Deps = proplists:get_value(deps, Config),
        ?assertEqual([{zev, "~> 0.15.0"}, {zev_cli, "~> 0.15.0"}, {zev_dev, "~> 0.15.0"}], Deps),
        ?assert(zev_cli_registry:configured(Config)),
        ?assertNot(filelib:is_dir(filename:join(Root, "vendor"))),
        ?assertNot(filelib:is_file(filename:join(Root, "rebar.lock"))),
        ?assertEqual(read(bundle(), "priv/bin/zev"), read(Root, "bin/zev")),
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, new, false)),
        ?assertEqual(<<"cli_example\n">>, read(Root, ".zev"))
    end).

generated_bind_address_test() -> with_project(fun(Root) ->
    Previous = os:getenv("BIND_IP"),
    File = filename:join(Root, "src/cli_example.erl"),
    {ok, cli_example, Beam, _} = compile:file(File, [binary, return_errors, return_warnings]),
    {module, cli_example} = code:load_binary(cli_example, File, Beam),
    try
        true = os:unsetenv("BIND_IP"),
        ?assertMatch(#{ip := {127, 0, 0, 1}, views := #{layout := ~"layouts/site"}},
            cli_example:config()),
        true = os:putenv("BIND_IP", "0.0.0.0"),
        ?assertMatch(#{ip := {0, 0, 0, 0}}, cli_example:config()),
        true = os:putenv("BIND_IP", "::"),
        ?assertMatch(#{ip := {0, 0, 0, 0, 0, 0, 0, 0}}, cli_example:config()),
        true = os:putenv("BIND_IP", "invalid"),
        ?assertError({badmatch, {error, einval}}, cli_example:config())
    after
        code:purge(cli_example),
        code:delete(cli_example),
        case Previous of
            false -> os:unsetenv("BIND_IP");
            Value -> os:putenv("BIND_IP", Value)
        end
    end
end).

fixed_page_preview_and_registration_test() -> with_project(fun(Root) ->
    Original = read(Root, "src/cli_example.erl"),
    Layout = read(Root, "priv/views/layouts/site.mustache"),
    Options = #{template_only => true, path => "/members/:id"},
    {Plan, Route} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "members/show", Options),
    ?assertEqual(~"{get, <<\"/members/:id\">>, zev_view:page(<<\"members/show\">>, #{data => #{title => <<\"members/show\">>}})}", Route),
    ?assertEqual(2, length([P || {create, _, _, _} = P <- Plan])),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Original, read(Root, "src/cli_example.erl")),
    ?assertNot(filelib:is_file(filename:join(Root, "priv/views/members/show.mustache"))),
    assert_plan_compiles(Plan, "test/cli_example_members_show_page_tests.erl"),
    Test = content(Plan, "test/cli_example_members_show_page_tests.erl"),
    ?assertNotEqual(nomatch, binary:match(Test, ~"zev_web:request(get, <<\"/members/example\">>)")),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_members_show_page.erl"))),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example.erl"), Route)),
    ?assertEqual(Layout, read(Root, "priv/views/layouts/site.mustache")),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "duplicate",
        #{template_only => true, path => "/members/:other"})),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "scripted",
        #{template_only => true, script => true}))
end).

fixed_page_manual_test() -> with_project(fun(Root) ->
    Source = filename:join(Root, "src/cli_example.erl"),
    Original = ~"-module(cli_example).\nroutes() -> other:routes().\n",
    ok = file:write_file(Source, Original),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{template_only => true})),
    {Plan, Route} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{template_only => true, no_route => true}),
    ?assertEqual(2, length(Plan)),
    Exports = assert_plan_compiles(Plan, "test/cli_example_about_page_tests.erl"),
    ?assert(lists:member({config, 0}, Exports)),
    ?assert(lists:member({routes, 0}, Exports)),
    Test = content(Plan, "test/cli_example_about_page_tests.erl"),
    ?assertNotEqual(nomatch, binary:match(Test, Route)),
    ?assertNotEqual(nomatch, binary:match(Test, ~"zev:compile(?MODULE")),
    ?assertNotEqual(nomatch, binary:match(Test, ~"maps:with([views, static, asset_manifest]")),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(Original, read(Root, "src/cli_example.erl"))
end).

fixed_page_collisions_are_atomic_test() -> with_project(fun(Root) ->
    Original = read(Root, "src/cli_example.erl"),
    {First, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "a/b", #{template_only => true}),
    ok = zev_cli_files:apply(Root, First, existing, false),
    Registered = read(Root, "src/cli_example.erl"),
    ?assertNotEqual(Original, Registered),
    {Collision, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "a_b", #{template_only => true}),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Collision, existing, false)),
    ?assertEqual(Registered, read(Root, "src/cli_example.erl")),
    ?assertNot(filelib:is_file(filename:join(Root, "priv/views/a_b.mustache")))
end).

page_script_preview_and_collision_test() -> with_project(fun(Root) ->
    OldLayout = read(Root, "priv/views/layouts/site.mustache"),
    Options = #{path => "/members/:id", script => true},
    {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "members/show", Options),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertNot(filelib:is_file(filename:join(Root, "priv/static/pages/members/show.js"))),
    assert_plan_compiles(Plan, "src/cli_example_members_show_page.erl"),
    assert_plan_compiles(Plan, "test/cli_example_members_show_page_tests.erl"),
    ScriptTest = content(Plan, "test/cli_example_members_show_page_tests.erl"),
    ?assertEqual(nomatch, binary:match(ScriptTest, ~"/static/pages/")),
    ?assertNotEqual(nomatch, binary:match(ScriptTest, ~"zev:config(cli_example)")),
    ?assertNotEqual(nomatch, binary:match(ScriptTest, ~"zev_web:request(get, ScriptUrl)")),
    ?assertNotEqual(nomatch, binary:match(content(Plan, "src/cli_example_members_show_page.erl"),
        ~"zev_assets:url(Ctx, ~\"pages/members/show.js\")")),
    ?assertNotEqual(nomatch, binary:match(content(Plan, "priv/views/members/show.mustache"),
        ~"data-title=\"{{data.title}}\"")),
    ?assertNotEqual(nomatch, binary:match(content(Plan, "priv/static/pages/members/show.js"),
        ~"status.textContent")),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(OldLayout, read(Root, "priv/views/layouts/site.mustache")),
    ?assertNotEqual(nomatch, binary:match(OldLayout, ~"{{{head}}}")),
    {Manual, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "manual", #{script => true, no_route => true}),
    assert_plan_compiles(Manual, "src/cli_example_manual_page.erl"),
    assert_plan_compiles(Manual, "test/cli_example_manual_page_tests.erl"),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false))
end).

script_collision_prevents_page_writes_test() -> with_project(fun(Root) ->
    Script = filename:join(Root, "priv/static/pages/about.js"),
    ok = filelib:ensure_dir(Script),
    ok = file:write_file(Script, ~"// application owned"),
    Original = read(Root, "src/cli_example.erl"),
    {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{script => true}),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(Original, read(Root, "src/cli_example.erl")),
    ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_about_page.erl")))
end).

project_discovery_test() ->
    with_project(fun(Root) ->
        Expected = #{root => Root, app => "cli_example", build_root => Root},
        ?assertEqual(Expected, zev_cli:project(Root)),
        ?assertEqual(Expected, zev_cli:project(filename:join(Root, "src"))),
        ?assertEqual(Expected, zev_cli:project(filename:join(Root, "src/..")))
    end).

%% Only a regular file named .zev marks a project. A folder by that name is
%% stepped over, whether it lies above the app or between it and where the
%% command runs.
marker_folder_is_not_a_project_test() -> with_dir(fun(Dir) ->
    ok = file:make_dir(filename:join(Dir, ".zev")),
    {Root, Plan} = zev_cli_scaffold:new(bundle(), Dir, "cli_example"),
    ok = zev_cli_files:apply(Root, Plan, new, false),
    Inner = filename:join(Root, "src/pages"),
    ok = filelib:ensure_dir(filename:join(Inner, ".zev/placeholder")),
    ?assertEqual(#{root => Root, app => "cli_example", build_root => Root}, zev_cli:project(Inner)),
    ?assertEqual(Root, zev_cli_files:project_root(Inner)),
    Beside = filename:join(Dir, "notes"), ok = file:make_dir(Beside),
    ?assertNotEqual(Dir, zev_cli_files:project_root(Beside)),
    %% A link to the marker file is still a marker, as it always was.
    ok = file:make_symlink(filename:join(Root, ".zev"), filename:join(Beside, ".zev")),
    ?assertEqual(Beside, zev_cli_files:project_root(Beside))
end).

%% The installed command finds the project before it loads the rest of the CLI.
%% Below a stray .zev folder it must still answer for itself.
installed_launcher_steps_over_marker_folder_test_() -> {timeout, 60, fun() -> with_dir(fun(Dir) ->
    Install = filename:join(Dir, "install"), Launcher = filename:join(Install, "bin/zev.escript"),
    ok = filelib:ensure_dir(Launcher),
    {ok, _} = file:copy(filename:join(bundle(), "priv/bin/zev-global.escript"), Launcher),
    [ok = file:make_symlink(filename:join(bundle(), Part), filename:join(Install, Part)) || Part <- ["src", "priv"]],
    Below = filename:join(Dir, "stray/work"),
    ok = filelib:ensure_dir(filename:join(Dir, "stray/.zev/placeholder")), ok = filelib:ensure_dir(filename:join(Below, "placeholder")),
    Run = fun(Cwd) ->
        Port = open_port({spawn_executable, os:find_executable("escript")}, [binary, exit_status, stderr_to_stdout,
            {args, [Launcher, "--version"]}, {cd, Cwd}]),
        (fun Collect(Acc) -> receive
            {Port, {data, Data}} -> Collect([Data | Acc]);
            {Port, {exit_status, Status}} -> {Status, iolist_to_binary(lists:reverse(Acc))}
        end end)([])
    end,
    ?assertEqual({0, iolist_to_binary(["zev ", zev_cli:version(), "\n"])}, Run(Below)),
    %% A marker file still hands the command to that app's own launcher.
    ok = file:write_file(filename:join(Below, ".zev"), ~"some_app\n"),
    ?assertMatch({1, <<"zev: This app is missing bin/zev.", _/binary>>}, Run(Below))
end) end}.

shared_build_project_test() ->
    with_dir(fun(BuildRoot) ->
        Root = filename:join(BuildRoot, "docs/site"),
        ok = filelib:ensure_dir(filename:join(Root, "src/placeholder")),
        ok = file:write_file(filename:join(BuildRoot, "rebar.config"), <<"{deps, []}.\n">>),
        ok = file:write_file(filename:join(Root, ".zev"), <<"zev_docs\nbuild_root=../..\n">>),
        ?assertEqual(#{root => Root, app => "zev_docs", build_root => BuildRoot},
            zev_cli:project(filename:join(Root, "src"))),
        %% A loaded framework app is valid for generation, though reserved for new apps.
        Source = <<"-module(zev_docs).\nroutes() ->\n    Shared = [],\n    [{get, <<\"/\">>, Shared, handler}].\n">>,
        ok = file:write_file(filename:join(Root, "src/zev_docs.erl"), Source),
        {Plan, Route} = zev_cli_scaffold:page(bundle(), Root, "zev_docs", "about", #{}),
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        ?assert(filelib:is_regular(filename:join(Root, "src/zev_docs_about_page.erl"))),
        ?assert(filelib:is_regular(filename:join(Root, "priv/views/about.mustache"))),
        ?assert(filelib:is_regular(filename:join(Root, "test/zev_docs_about_page_tests.erl"))),
        ?assertNot(filelib:is_dir(filename:join(BuildRoot, "src"))),
        Updated = read(Root, "src/zev_docs.erl"),
        ?assertNotEqual(nomatch, binary:match(Updated, Route)),
        ?assertNotEqual(nomatch, binary:match(Updated, <<"Shared = [],">>))
    end).

invalid_project_config_test() ->
    with_project(fun(Root) ->
        lists:foreach(fun(Config) ->
            ok = file:write_file(filename:join(Root, ".zev"), Config),
            ?assertThrow({cli_error, _}, zev_cli:project(Root))
        end, [<<>>, <<"end\n">>, <<"../escape\n">>,
            <<"cli_example\nbuild_root=\n">>, <<"cli_example\nbuild_root=/tmp\n">>,
            <<"cli_example\nbuild_root=..\n">>, <<"cli_example\nunknown=value\n">>,
            <<"cli_example\nbuild_root=.\nbuild_root=.\n">>]),
        ok = file:write_file(filename:join(Root, ".zev"), <<"cli_example\nbuild_root=.\n">>),
        ?assertMatch(#{build_root := Root}, zev_cli:project(Root)),
        ok = file:delete(filename:join(Root, "rebar.config")),
        ?assertThrow({cli_error, _}, zev_cli:project(Root))
    end).

shared_build_root_boundary_test() ->
    with_dir(fun(Parent) ->
        Root = filename:join(Parent, "project"),
        [ok = filelib:ensure_dir(filename:join(Parent, P)) ||
            P <- ["project/src/unused", "project-other/rebar.config", "project/nested/rebar.config"]],
        [ok = file:write_file(filename:join(Parent, P), <<"{deps, []}.\n">>) ||
            P <- ["rebar.config", "project-other/rebar.config", "project/nested/rebar.config"]],
        lists:foreach(fun(Relative) ->
            ok = file:write_file(filename:join(Root, ".zev"),
                iolist_to_binary(["boundary_app\nbuild_root=", Relative, "\n"])),
            ?assertThrow({cli_error, _}, zev_cli:project(Root))
        end, ["../project-other", "nested"]),
        ok = file:write_file(filename:join(Root, ".zev"), <<"boundary_app\nbuild_root=..\n">>),
        ?assertEqual(#{root => Root, app => "boundary_app", build_root => Parent},
            zev_cli:project(filename:join(Root, "src")))
    end).

page_route_and_preview_test() ->
    with_project(fun(Root) ->
        Old = read(Root, "src/cli_example.erl"),
        {Plan, Route} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "members/show", #{path => "/members/:id"}),
        ?assertEqual(<<"{get, <<\"/members/:id\">>, zev_view:page(cli_example_members_show_page)}">>, Route),
        ok = zev_cli_files:apply(Root, Plan, existing, true),
        ?assertEqual(Old, read(Root, "src/cli_example.erl")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_members_show_page.erl"))),
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example.erl"), Route)),
        ?assertNotEqual(nomatch, binary:match(read(Root, "test/cli_example_members_show_page_tests.erl"), <<"/members/example">>)),
        ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "other", #{path => "/members/:name"}))
    end).

duplicate_route_variants_test() ->
    Routes = [
        "{get, <<\"/members/:id\">>, handler}",
        "{get, <<\"/members/:id\">>, [middleware], handler}",
        "{<<\"GET\">>, <<\"/members/:id\">>, handler}",
        "{<<\"GET\">>, <<\"/members/:id\">>, [middleware], handler}"
    ],
    lists:foreach(fun(Route) -> with_project(fun(Root) ->
        Source = iolist_to_binary(["-module(cli_example).\nroutes() -> [", Route, "].\n"]),
        ok = file:write_file(filename:join(Root, "src/cli_example.erl"), Source),
        ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "other",
            #{path => "/members/:name"})),
        ?assertEqual(Source, read(Root, "src/cli_example.erl")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_other_page.erl")))
    end) end, Routes).

post_route_allows_get_generation_test() ->
    with_project(fun(Root) ->
        Source = <<"-module(cli_example).\nroutes() -> [{post, <<\"/members/:id\">>, [middleware], handler}].\n">>,
        ok = file:write_file(filename:join(Root, "src/cli_example.erl"), Source),
        ?assertMatch({_, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "other",
            #{path => "/members/:name"}))
    end).

invalid_pages_and_paths_test() ->
    with_project(fun(Root) ->
        lists:foreach(fun(Name) ->
            ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", Name, #{}))
        end, ["../oops", "", "a//b", "a/", "../", "a-b", "a/end", "a\"b"]),
        lists:foreach(fun(Path) ->
            ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{path => Path}))
        end, ["relative", "/a//b", "/..", "/a/../b", "/x/:id/:id", "/\"evil", "/?q=x", "/"])
    end).

file_collision_prevents_all_writes_test() ->
    with_project(fun(Root) ->
        Existing = filename:join(Root, "priv/views/about.mustache"),
        ok = file:write_file(Existing, <<"User-owned content">>),
        Old = read(Root, "src/cli_example.erl"),
        {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}),
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
        ?assertEqual(<<"User-owned content">>, read(Root, "priv/views/about.mustache")),
        ?assertEqual(Old, read(Root, "src/cli_example.erl")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_about_page.erl")))
    end).

failed_write_rolls_back_created_files_test() ->
    with_project(fun(Root) ->
        Old = read(Root, "src/cli_example.erl"),
        %% Fail after two successful writes, including a partial replacement.
        Creates = [{create, Name, <<"new">>, 8#644} || Name <- ["first.txt", "second.txt"]],
        Plan = Creates ++ [{replace, "src/cli_example.erl", Old, invalid_iodata}],
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
        ?assertEqual(Old, read(Root, "src/cli_example.erl")),
        [?assertNot(filelib:is_file(filename:join(Root, Name))) ||
            Name <- ["first.txt", "second.txt"]],
        ?assertEqual([], filelib:wildcard(filename:join(Root, "src/*.zev-*")))
    end).

flattened_module_collision_test() ->
    with_project(fun(Root) ->
        {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "a/b", #{}),
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        {Collision, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "a_b", #{}),
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Collision, existing, false)),
        ?assertNot(filelib:is_file(filename:join(Root, "priv/views/a_b.mustache")))
    end).

computed_routes_require_manual_registration_test() ->
    with_project(fun(Root) ->
        File = filename:join(Root, "src/cli_example.erl"),
        Edited = <<"-module(cli_example).\nroutes() -> other:routes().\n">>,
        ok = file:write_file(File, Edited),
        ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{})),
        {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{no_route => true}),
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        ?assertEqual(Edited, read(Root, "src/cli_example.erl")),
        ?assertNotEqual(nomatch, binary:match(read(Root, "test/cli_example_about_page_tests.erl"), <<"cli_example_about_page:get">>))
    end).

route_insertion_preserves_source_test() ->
    Sources = [
        <<"-module(cli_example).\nroutes() -> [].\n">>,
        <<"-module(cli_example).\nroutes ( ) -> [ ].\n">>,
        <<"-module(cli_example).\nroutes() -> [\n    ].\n">>,
        <<"-module(cli_example).\nroutes() -> [{get, <<\"/old\">>, old}].\n">>,
        <<"-module(cli_example).\r\nroutes() -> [\r\n        %% zev:routes\r\n        {get, <<\"/old\">>, old}\r\n    ].\r\n">>,
        <<"-module(cli_example).\n%% Hello, \x{00e9}! routes() -> [fake].\nroutes() -> [\n        % keep this comment\n        {get, <<\"/old\">>, old}\n    ].\nother() -> \"routes() -> []\".\n"/utf8>>
    ],
    lists:foreach(fun(Source) -> with_project(fun(Root) ->
        ok = file:write_file(filename:join(Root, "src/cli_example.erl"), Source),
        {Plan, Route} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}),
        [{replace, _, Source, Updated}] = [P || P = {replace, _, _, _} <- Plan],
        ?assertNotEqual(nomatch, binary:match(Updated, Route)),
        %% Everything outside the inserted text is byte-for-byte unchanged.
        {Start, _} = binary:match(Updated, Route),
        Extra = byte_size(Updated) - byte_size(Source),
        Starts = [Start, Start - 9, Start - 10],
        ?assert(lists:any(fun(N) ->
            N >= 0 andalso N + Extra =< byte_size(Updated) andalso
                <<(binary:part(Updated, 0, N))/binary,
                  (binary:part(Updated, N + Extra, byte_size(Updated) - N - Extra))/binary>> =:= Source
        end, Starts)),
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "duplicate", #{path => "/about"}))
    end) end, Sources).

unsafe_route_shapes_test() ->
    Bodies = ["[] ++ extra:routes()", "[X || X <- extra:routes()]", "[first | extra:routes()]",
              "Routes = [], Routes", "?ROUTES"],
    lists:foreach(fun(Body) -> with_project(fun(Root) ->
        Source = iolist_to_binary(["-module(cli_example).\nroutes() -> ", Body, ".\n"]),
        ok = file:write_file(filename:join(Root, "src/cli_example.erl"), Source),
        ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{})),
        ?assertEqual(Source, read(Root, "src/cli_example.erl")),
        ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_about_page.erl")))
    end) end, Bodies).

changed_routes_prevent_writes_test() ->
    with_project(fun(Root) ->
        {Plan, _} = zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}),
        ok = file:write_file(filename:join(Root, "src/cli_example.erl"), <<"user edit">>),
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
        ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_about_page.erl"))),
        ?assertEqual(<<"user edit">>, read(Root, "src/cli_example.erl"))
    end).

symlinks_and_unsafe_paths_test() ->
    with_dir(fun(Dir) ->
        Root = filename:join(Dir, "project"),
        Outside = filename:join(Dir, "outside"),
        ok = file:make_dir(Root),
        ok = file:make_dir(Outside),
        ok = file:make_symlink(Outside, filename:join(Root, "src")),
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, [{create, "src/evil.erl", <<>>, 8#644}], existing, false)),
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, [{create, "../evil", <<>>, 8#644}], existing, false)),
        ok = file:make_symlink("missing", filename:join(Root, "broken")),
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, [{create, "broken", <<>>, 8#644}], existing, false)),
        ?assertEqual({ok, []}, file:list_dir(Outside))
    end).

new_generator_commands_test() ->
    ?assertEqual({generate, "template", "members/card", #{dry_run => true}},
        zev_cli:parse(["g", "template", "members/card", "--dry-run"])),
    ?assertEqual({generate, "model", "member", #{fields => ["name:text", "active:boolean"]}},
        zev_cli:parse(["generate", "model", "member", "name:text", "active:boolean"])),
    ?assertEqual({generate, "resource", "todo", #{fields => ["title:text", "done:boolean"],
        path => "/todos", search => "title", display => "title", with_delete => true}},
        zev_cli:parse(["g", "resource", "todo", "title:text", "done:boolean", "--path", "/todos",
            "--search", "title", "--display", "title", "--with-delete"])),
    ?assertEqual({generate, "resource", "todo", #{fields => ["title:text"],
        path => "/todos", manual_database => true}},
        zev_cli:parse(["g", "resource", "todo", "title:text", "--path", "/todos",
            "--manual-database"])),
    ?assertEqual({generate, "route", "health", #{path => "/health", method => "POST", no_route => true}},
        zev_cli:parse(["g", "route", "health", "--path", "/health", "--method", "POST", "--no-route"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <- [
        ["g", "template", "card", "--path", "/card"],
        ["g", "model", "member", "--no-route"],
        ["g", "route", "health", "--method"],
        ["g", "resource", "member", "name:text", "--path", "/members", "--path", "/other"]]].

launcher_bootstrap_contract_test() ->
    Script = zev_cli_files:read(filename:join(bundle(), "priv/bin/zev.escript")),
    [?assertNotEqual(nomatch, binary:match(Script, Text)) || Text <- [
        <<"Bootstrapping this project's pinned Ze'ev CLI">>,
        <<"--dry-run prevents project source writes after bootstrap">>,
        <<"blocked network access">>, <<"missing repository permission">>,
        <<"SSH credentials">>]].

generator_files_and_preview_test() -> with_project(fun(Root) ->
    [begin
        Options = case Kind of "template" -> #{}; "route" -> #{path => "/health"};
            _ -> #{fields => ["name:text", "score:nullable_integer", "active:boolean"], path => "/members"} end,
        {Plan, _} = zev_cli_generate:plan(Kind, bundle(), Root, "cli_example", Name, Options),
        ok = zev_cli_files:apply(Root, Plan, existing, true),
        [?assertNot(filelib:is_file(filename:join(Root, Rel))) || {create, Rel, _, _} <- Plan],
        ok = zev_cli_files:apply(Root, Plan, existing, false),
        [begin
            Path = filename:join(Root, Rel),
            ?assertEqual(nomatch, binary:match(read(Root, Rel), <<"@@">>)),
            case filename:extension(Path) of
                ".erl" -> assert_generated_compiles(Path);
                _ -> ok
            end
        end || {create, Rel, _, _} <- Plan],
        ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false))
    end || {Kind, Name} <- [{"template", "cards/member"}, {"route", "health"},
        {"model", "team"}, {"resource", "member"}]]
end).

resource_options_and_database_wiring_test() -> with_project(fun(Root) ->
    Options = #{fields => ["title:text", "notes:nullable_text", "done:boolean",
        "verified:nullable_boolean"], path => "/todos", search => "title,notes",
        display => "title", with_delete => true},
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "todo", Options),
    Exports = assert_plan_compiles(Plan, "src/cli_example_todo_page.erl"),
    [?assert(lists:member({Action, 1}, Exports)) ||
        Action <- [index, new, show, edit, create, update, delete, render]],
    ?assertNot(lists:member({get, 1}, Exports)),
    ?assertNot(lists:member({post, 1}, Exports)),
    Page = content(Plan, "src/cli_example_todo_page.erl"),
    Index = content(Plan, "priv/views/todo/index.mustache"),
    Show = content(Plan, "priv/views/todo/show.mustache"),
    New = content(Plan, "priv/views/todo/new.mustache"),
    App = replacement(Plan, "src/cli_example.erl"),
    PathExports = assert_plan_compiles(Plan, "src/cli_example_todo_paths.erl"),
    [?assert(lists:member(Function, PathExports)) || Function <-
        [{collection, 0}, {pattern, 1}, {index, 0}, {new, 0}, {show, 1}, {edit, 1}, {delete, 1}]],
    ?assertNotEqual(nomatch, binary:match(Page, <<"search_fields() -> [title, notes]">>)),
    [?assertNotEqual(nomatch, binary:match(Page,
        iolist_to_binary(["zev_view:page(cli_example_todo_page, ", atom_to_list(Action), ")"]))) ||
        Action <- [index, new, show, edit, create, update, delete]],
    ?assertNotEqual(nomatch, binary:match(Page, ~"cli_example_todo_paths:pattern(delete)")),
    ?assertNotEqual(nomatch, binary:match(App, ~"cli_example_todo_page:routes()")),
    ?assertNotEqual(nomatch, binary:match(Page, <<"Authorization seam">>)),
    ?assertNotEqual(nomatch, binary:match(Index, <<"{{label}}">>)),
    ?assertNotEqual(nomatch, binary:match(Show, <<"Deleting cannot be undone">>)),
    ?assertNotEqual(nomatch, binary:match(New, ~"{{> todo/fields}}")),
    Fields = content(Plan, "priv/views/todo/fields.mustache"),
    ?assertNotEqual(nomatch, binary:match(Fields, <<"<select name=\"done\">">>)),
    ?assertNotEqual(nomatch, binary:match(Fields, <<">unset</option>">>)),
    ?assertNotEqual(nomatch, binary:match(App, <<"-export([database/0, children/0]).">>)),
    ?assertNotEqual(nomatch, binary:match(App, <<"cli_example_db:options()">>)),
    _ = content(Plan, "src/cli_example_db.erl"),
    ?assertEqual([], [Op || Op <- Plan, element(2, Op) =:= "test/cli_example_test_db.erl"]),
    TestExports = assert_plan_compiles(Plan, "test/cli_example_todo_page_tests.erl"),
    ?assert(lists:member({routes, 0}, TestExports)),
    ?assert(lists:member({config, 0}, TestExports)),
    BrowserTests = content(Plan, "test/cli_example_todo_page_tests.erl"),
    ?assertNotEqual(nomatch, binary:match(BrowserTests,
        ~"zev_store:temporary(cli_example_db:models()")),
    ?assertNotEqual(nomatch, binary:match(BrowserTests, ~"status := 403")),
    ?assertNotEqual(nomatch, binary:match(BrowserTests, ~"status := 422")),
    ?assertNotEqual(nomatch, binary:match(BrowserTests, ~"status := 409")),
    ok
end).

resource_test_fixtures_preserve_owned_and_manual_backends_test() -> with_project(fun(Root) ->
    Helper = "test/cli_example_test_db.erl",
    Owned = ~"%% Application-owned fixture and custom adapter setup.\n",
    ok = file:write_file(filename:join(Root, Helper), Owned),
    Options = #{fields => ["title:text"], path => "/todos", no_route => true},
    {Standard, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "todo", Options),
    ?assertEqual([], [Op || Op <- Standard, element(2, Op) =:= Helper]),
    ?assertNotEqual(nomatch, binary:match(content(Standard, "test/cli_example_todo_page_tests.erl"),
        ~"browser_journey_test()")),
    ?assertNotEqual(nomatch, binary:match(content(Standard, "docs/generated/todo.md"),
        ~"This scope also applies with `--no-route`")),
    ok = file:write_file(filename:join(Root, "src/cli_example_db.erl"),
        ~"-module(cli_example_db).\n"),
    {Manual, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "todo",
        Options#{manual_database => true}),
    Tests = content(Manual, "test/cli_example_todo_page_tests.erl"),
    ?assertEqual(nomatch, binary:match(Tests, ~"zev_store:temporary")),
    ?assertEqual(nomatch, binary:match(Tests, ~"browser_journey_test")),
    ?assertNotEqual(nomatch, binary:match(Tests, ~"new_form_test()")),
    ?assertEqual([], [Op || Op <- Manual, element(2, Op) =:= Helper]),
    ?assertEqual(Owned, read(Root, Helper)),
    assert_plan_compiles(Manual, "test/cli_example_todo_page_tests.erl")
end).

resource_without_delete_action_test() -> with_project(fun(Root) ->
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "book",
        #{fields => ["title:text"], path => "/books"}),
    Exports = assert_plan_compiles(Plan, "src/cli_example_book_page.erl"),
    ?assertNot(lists:member({delete, 1}, Exports)),
    ?assertEqual(nomatch, binary:match(replacement(Plan, "src/cli_example.erl"), ~"pattern(delete)"))
end).

resource_paths_collision_preserves_owned_files_test() -> with_project(fun(Root) ->
    Path = "src/cli_example_member_paths.erl",
    Owned = ~"%% Application-owned path helpers.\n",
    ok = file:write_file(filename:join(Root, Path), Owned),
    Before = read(Root, "src/cli_example.erl"),
    Dependencies = read(Root, "rebar.config"),
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "member",
        #{fields => ["name:text"], path => "/members"}),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(Owned, read(Root, Path)),
    ?assertEqual(Before, read(Root, "src/cli_example.erl")),
    ?assertEqual(Dependencies, read(Root, "rebar.config")),
    ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_member.erl")))
end).

resource_option_validation_test() -> with_project(fun(Root) ->
    Base = #{fields => ["title:text", "count:integer"], path => "/todos"},
    {IdPlan, _} = zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "todo", Base#{display => "id", no_route => true}),
    assert_plan_compiles(IdPlan, "src/cli_example_todo_page.erl"),
    [?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "todo", Options)) || Options <- [
            Base#{search => "count"}, Base#{search => "missing"}, Base#{search => "title,title"},
            Base#{display => "missing"}]]
end).

database_wiring_preserves_header_and_rejects_conflict_test() -> with_project(fun(Root) ->
    Source = filename:join(Root, "src/cli_example.erl"),
    Original = read(Root, "src/cli_example.erl"),
    ok = file:write_file(Source, <<"%% Copyright example\n", Original/binary>>),
    Base = #{fields => ["title:text"], path => "/todos", no_route => true},
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "todo", Base#{manual_database => true})),
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "todo", Base),
    Updated = replacement(Plan, "src/cli_example.erl"),
    ?assertMatch(<<"%% Copyright example\n-module(cli_example).\n-export([database/0, children/0]).\n", _/binary>>, Updated),
    Database = filename:join(Root, "src/cli_example_db.erl"),
    ok = file:write_file(Database, <<"-module(cli_example_db).\n">>),
    Book = Base#{path => "/books"},
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "book", Book)),
    {Manual, Instructions} = zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "book", Book#{manual_database => true}),
    ?assertEqual([], [File || File = {create, "src/cli_example_db.erl", _, _} <- Manual]),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions),
        ~"Register cli_example_book in your backend")),
    ?assertEqual(nomatch, binary:match(iolist_to_binary(Instructions), ~"db setup --offline")),
    ?assertEqual([], [Op || Op <- Manual, element(2, Op) =:= "config/sys.config"]),
    ok = file:delete(Database),
    ok = file:write_file(Source, <<Original/binary,
        "\ndatabase() -> {other_adapter, #{store => other_db:schema()}}.\n">>),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "book", Book)),
    ok = file:write_file(Database, <<"-module(cli_example_db).\n">>),
    {ManualConflict, _} = zev_cli_generate:plan("resource", bundle(), Root,
        "cli_example", "book", Book#{manual_database => true, no_route => true}),
    ManualApp = replacement(ManualConflict, "src/cli_example.erl"),
    ?assertNotEqual(nomatch, binary:match(ManualApp,
        <<"database() -> {other_adapter, #{store => other_db:schema()}}.">>))
end).

assert_generated_compiles(Path) ->
    {ok, Module, Beam, Warnings} = compile:file(Path, [binary, return_errors, return_warnings]),
    %% The standalone CLI package does not depend on the page runtime.
    Unexpected = [Warning || {_, Entries} <- Warnings, Warning <- Entries,
        not lists:any(fun(B) ->
            code:which(B) =:= non_existing andalso element(3, Warning) =:= {undefined_behaviour, B}
        end, [zev_page, zev_model])],
    ?assertEqual([], Unexpected),
    {ok, {Module, [{exports, Exports}]}} = beam_lib:chunks(Beam, [exports]),
    Exports.

method_route_collisions_test() -> with_project(fun(Root) ->
    Original = <<"-module(cli_example).\nroutes() -> [\n    % preserve this comment\n    {<<\"POST\">>, <<\"/members/:old\">>, fun(_) -> ok end}\n].\n">>,
    ok = file:write_file(filename:join(Root, "src/cli_example.erl"), Original),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("route", bundle(), Root, "cli_example", "duplicate",
        #{method => "post", path => "/members/:new"})),
    {Plan, _} = zev_cli_generate:plan("route", bundle(), Root, "cli_example", "read",
        #{path => "/members/:id"}),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example.erl"), <<"% preserve this comment">>)),
    ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "read_again",
        #{path => "/members/:another"}))
end).

invalid_generator_input_test() -> with_project(fun(Root) ->
    [?assertThrow({cli_error, _}, zev_cli_generate:plan(Kind, bundle(), Root, "cli_example", Name, Opts)) ||
        {Kind, Name, Opts} <- [
            {"template", "../escape", #{}}, {"template", "a//b", #{}},
            {"route", "health", #{}}, {"route", "health", #{path => "/ok", method => "TRACE"}},
            {"route", "health", #{path => "/bad?path"}},
            {"model", "member", #{fields => []}},
            {"model", "sqlite_books", #{fields => ["title:text"]}},
            {"model", "pg_books", #{fields => ["title:text"]}},
            {"model", "member", #{fields => ["ctid:text"]}},
            {"model", "member", #{fields => ["name:text", "name:integer"]}},
            {"model", "member", #{fields => ["csrf:text"]}},
            {"model", "member", #{fields => ["name:imaginary"]}},
            {"model", "member", #{fields => ["end:text"]}},
            {"model", "member", #{fields => ["name:text:extra"]}},
            {"resource", "member", #{fields => ["name:text"], path => "/"}},
            {"resource", "member", #{fields => ["name:text"], path => "/teams/:id/members"}}]]
end).

resource_collision_and_manual_routes_test() -> with_project(fun(Root) ->
    Source = filename:join(Root, "src/cli_example.erl"),
    Original = read(Root, "src/cli_example.erl"),
    ok = filelib:ensure_dir(filename:join(Root, "priv/views/member/edit.mustache")),
    ok = file:write_file(filename:join(Root, "priv/views/member/edit.mustache"), <<"owned">>),
    Opts = #{fields => ["name:text"], path => "/members"},
    {Plan, _} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "member", Opts),
    ?assertEqual(1, length([R || R = {replace, "src/cli_example.erl", _, _} <- Plan])),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertNot(filelib:is_file(filename:join(Root, "src/cli_example_member.erl"))),
    ?assertEqual(Original, read(Root, "src/cli_example.erl")),
    Computed = <<"-module(cli_example).\n-export([config/0]).\n"
        "routes() -> other:routes().\nconfig() -> #{}.\n">>,
    ok = file:write_file(Source, Computed),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "book", Opts)),
    {Manual, Instructions} = zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "book", Opts#{no_route => true}),
    ?assertEqual(1, length([R || R = {replace, "src/cli_example.erl", _, _} <- Manual])),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Instructions), <<"cli_example_db:assign/2">>)),
    ok = zev_cli_files:apply(Root, Manual, existing, false),
    Updated = read(Root, "src/cli_example.erl"),
    ?assertNotEqual(nomatch, binary:match(Updated, <<"routes() -> other:routes().">>)),
    ?assertNotEqual(nomatch, binary:match(Updated, <<"database() ->">>))
end).

with_project(Fun) ->
    with_dir(fun(Dir) ->
        {Root, Plan} = zev_cli_scaffold:new(bundle(), Dir, "cli_example"),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        Fun(Root)
    end).

bundle() ->
    filename:dirname(code:priv_dir(zev_cli)).
read(Root, Rel) -> zev_cli_files:read(filename:join(Root, Rel)).
content(Plan, Path) ->
    [Data] = [D || {create, P, D, _} <- Plan, P =:= Path], Data.
replacement(Plan, Path) ->
    [Data] = [D || {replace, P, _, D} <- Plan, P =:= Path], Data.
assert_plan_compiles(Plan, Path) ->
    Data = content(Plan, Path),
    Temp = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-generated-" ++ integer_to_list(erlang:unique_integer([positive])) ++ ".erl"),
    ok = file:write_file(Temp, Data),
    try assert_generated_compiles(Temp) after file:delete(Temp) end.
with_dir(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-cli-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    try Fun(Dir) after file:del_dir_r(Dir) end.
