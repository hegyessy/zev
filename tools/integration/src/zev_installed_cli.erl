-module(zev_installed_cli).
-export([check/2]).

check(Root, Command) ->
    zev_tool_files:temporary(fun(Work) ->
        %% An installed command comes with a released version and its registry.
        Env = zev_tool_registry:fixture(Root, Work, Command =/= undefined, zev_tool_git:environment("CLI Test")),
        #{status := 0, stdout := Json} = zev_tool_process:capture(["escript",
            filename:join(Root, "scripts/release_metadata"), "--current", "--json"],
            #{cwd => Root, env => Env}, 180000),
        Version = json:decode(Json),
        Cli = case Command of
            undefined ->
                Bundle = filename:join(Work, "installed bundle"),
                run([zev_tool_registry:source(Root, Env, "scripts/package_cli.sh"), Bundle], Work, Env),
                false = filelib:is_dir(filename:join(Bundle, "apps")),
                filename:join(Bundle, "bin/zev");
            _ -> Command
        end,
        true = contains(run([Cli, "--version"], Work, Env), <<"zev ", Version/binary>>),
        run([Cli, "new", "installed_app"], Work, Env),
        App = filename:join(Work, "installed_app"),
        true = filelib:is_file(filename:join(App, "README.md")),
        false = filelib:is_dir(filename:join(App, "vendor")),
        doctor_cold(Root, Cli, Work, App, Env),
        Preview = run([Cli, "g", "page", "hello", "--path", "/hello/:name", "--dry-run"],
            filename:join(App, "src"), Env),
        true = contains(Preview, <<"Bootstrapping this project's pinned Ze'ev CLI">>),
        true = contains(Preview, <<"--dry-run prevents project source writes after bootstrap">>),
        false = filelib:is_file(filename:join(App, "src/installed_app_hello_page.erl")),
        Warm = run([Cli, "g", "page", "hello", "--path", "/hello/:name"],
            filename:join(App, "src"), Env),
        false = contains(Warm, <<"Bootstrapping this project's pinned Ze'ev CLI">>),
        run([Cli, "test"], App, Env),
        true = filelib:is_file(filename:join(App, "rebar.lock")),
        WarmDoctor = run([Cli, "doctor"], App, Env),
        true = contains(WarmDoctor, <<"Ze'ev CLI (project)">>),
        true = contains(WarmDoctor, <<"locked ">>),
        true = contains(WarmDoctor, <<"packaged source checksums match">>),
        inventories(Cli, App, Env),
        delegation(Cli, Version, Work, Env),
        io:put_chars("Installed CLI passed: generation, dependency-hosted tests, inventories without workers, "
            "broken-app generation, read-only doctor with cold/warm dependencies, project delegation, exact arguments, and exit status.\n")
    end).

doctor_cold(Root, Cli, Work, App, Env) ->
    Outside = run([Cli, "doctor"], Work, Env),
    true = contains(Outside, <<"outside a Ze'ev project">>),
    Path = filename:dirname(filename:absname(Cli, Work)) ++ ":" ++ os:getenv("PATH"),
    Snippet = binary_to_list(zev_tool_guide:sample(Root, "cli_doctor")),
    Cold = run(["/bin/sh", "-c", Snippet], App, [{"PATH", Path} | Env], 1),
    true = contains(Cold, <<"Ze'ev CLI (global)">>),
    true = contains(Cold, <<"unavailable">>),
    false = contains(Cold, <<"Bootstrapping">>),
    false = filelib:is_dir(filename:join(App, "_build")),
    false = filelib:is_file(filename:join(App, "rebar.lock")),
    Local = run([filename:join(App, "bin/zev"), "doctor"], App, Env, 1),
    true = contains(Local, <<"Doctor will not fetch dependencies">>),
    false = filelib:is_dir(filename:join(App, "_build")).

inventories(Cli, App, Env) ->
    Source = filename:join(App, "src/installed_app.erl"),
    Original = zev_tool_files:read(Source),
    WithChildren = binary:replace(Original, <<"-export([routes/0, config/0]).">>,
        <<"-export([routes/0, config/0, children/0]).">>),
    WithRoutes = binary:replace(WithChildren, <<"routes() ->\n    [">>,
        unicode:characters_to_binary("routes() ->\n    [\n"
            "        {get, <<\"/café\"/utf8>>, fun(_) -> error(handler_must_not_run) end},\n"
            "        {get, <<\"/\", 255>>, fun(_) -> error(handler_must_not_run) end},")),
    ok = zev_tool_files:write(Source, <<WithRoutes/binary, "\nchildren() -> error(route_listing_started_workers).\n">>),
    Probe = filename:join(App, "priv/static/nested/probe.css"),
    Alias = filename:join(App, "priv/static/alias.css"),
    ok = zev_tool_files:write(Probe, <<"body {}\n">>),
    ok = zev_tool_files:write(filename:join(App, "priv/static/.secret"), <<"private\n">>),
    ok = file:make_symlink("nested/probe.css", Alias),
    Output = run([Cli, "routes"], filename:join(App, "src"), Env),
    Rows = [binary:split(Line, <<" ">>, [global, trim_all]) ||
        Line <- binary:split(Output, <<"\n">>, [global]), re:run(Line, <<"^(GET|POST|HEAD) ">>) =/= nomatch],
    [true = lists:member([<<"GET">>, Path], Rows) || Path <-
        [<<"/hello/:name">>, <<"/static/nested/probe.css">>, <<"/static/site.css">>,
         unicode:characters_to_binary("/café"), <<"/%FF">>]],
    false = lists:any(fun(Row) -> contains(lists:last(Row), <<"/.secret">>) orelse
        contains(lists:last(Row), <<"/alias.css">>) end, Rows),
    Utf8Rows = [Row || [_, Path] = Row <- Rows, Path =/= <<"/%FF">>],
    Utf8Rows = lists:sort(fun([MA, PA], [MB, PB]) -> {PA, MA} =< {PB, MB} end, Utf8Rows),
    true = contains(Output, <<"HEAD falls back to GET">>),
    ok = file:delete(Probe),
    false = contains(run([Cli, "routes"], App, Env), <<"/static/nested/probe.css">>),
    ok = file:delete(Alias),
    Current = zev_tool_files:read(Source),
    Duplicate = binary:replace(Current, <<"routes() ->">>,
        <<"routes() -> [{get, <<\"/duplicate/:id\">>, fun(_) -> zev_http:text(<<\"ok\">>) end},\n"
          "             {get, <<\"/duplicate/:name\">>, fun(_) -> zev_http:text(<<\"ok\">>) end}].\n\n"
          "unused_routes() ->">>),
    ok = zev_tool_files:write(Source, binary:replace(Duplicate, <<"-export([routes/0,">>,
        <<"-export([unused_routes/0, routes/0,">>)),
    DuplicateOutput = run([Cli, "routes"], App, Env, 1),
    true = contains(DuplicateOutput, <<"two routes resolve to the same method and path shape">>),
    true = contains(DuplicateOutput, <<"Remove one route">>),
    ok = zev_tool_files:write(Source, Current),
    ok = zev_tool_files:write(filename:join(App, "src/broken.erl"), <<"invalid Erlang\n">>),
    run([Cli, "g", "page", "about"], App, Env),
    run([Cli, "build"], App, Env, 1),
    run([Cli, "routes"], App, Env, 1).

delegation(Cli, Version, Work, Env) ->
    Project = filename:join(Work, "old project"), Launcher = filename:join(Project, "bin/zev"),
    Src = filename:join(Project, "src"),
    ok = filelib:ensure_dir(filename:join(Src, "placeholder")),
    ok = zev_tool_files:write(filename:join(Project, ".zev"), <<"old_app\n">>),
    ok = zev_tool_files:write(Launcher, <<"#!/usr/bin/env escript\n"
        "main([\"--version\"]) -> io:put_chars(\"project-selected-version\\n\");\n"
        "main([\"probe\", \"spaces ; $(not_a_command)\"]) -> halt(23).\n">>),
    #{status := 0, stdout := Selected, stderr := Note} = zev_tool_process:capture([Cli, "--version"],
        #{cwd => Src, env => Env}, 180000),
    <<"project-selected-version">> = string:trim(Selected),
    true = contains(Note, <<"The installed CLI, used by zev new, is ", Version/binary, ".">>),
    run([Cli, "probe", "spaces ; $(not_a_command)"], Src, Env, 23),
    true = contains(run([Cli, "doctor"], Src, Env, 1), <<"Ze'ev CLI (global)">>),
    run([Cli, "new", "nested_app", "--dry-run"], Project, Env),
    false = filelib:is_dir(filename:join(Project, "nested_app")),
    ok = file:delete(Launcher),
    true = contains(run([Cli, "help"], Src, Env, 1), <<"missing bin/zev">>).

run(Args, Cwd, Env) -> run(Args, Cwd, Env, 0).
run(Args, Cwd, Env, Expected) ->
    case zev_tool_process:run(Args, #{cwd => Cwd, env => Env}, 180000) of
        {Expected, Output} -> Output;
        {Status, Output} -> error({command_failed, Args, Expected, Status, Output})
    end.
contains(Bytes, Text) -> binary:match(Bytes, Text) =/= nomatch.
