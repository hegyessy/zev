%% Exercise the actual packaged launcher and documentation application.
-module(zev_docs_cli).
-export([check/2]).

check(Root, Installed) ->
    zev_tool_files:temporary(fun(Temporary) ->
        %% Erlang and the shell report physical cwd paths on macOS.
        Work = binary_to_list(string:trim(run(["/bin/pwd", "-P"], Temporary, []))),
        Env = [{"REBAR_CACHE_DIR", filename:join(Root, ".rebar3")}],
        Bundle = filename:join(Work, "installed cli"),
        run([filename:join(Root, "scripts/package_cli.sh"), Bundle], Work, Env),
        Packaged = filename:join(Bundle, "bin/zev"),
        commands(Root, Packaged, Work, Env),
        Cli = case Installed of undefined -> Packaged; _ -> Installed end,
        Inventory = run([Cli, "routes"], filename:join(Root, "docs/site/src"), Env),
        Rows = [binary:split(Line, <<" ">>, [global, trim_all]) ||
            Line <- binary:split(Inventory, <<"\n">>, [global]), lists:prefix("GET ", binary_to_list(Line))],
        true = lists:member([<<"GET">>, <<"/docs/:slug">>], Rows),
        true = lists:member([<<"GET">>, <<"/static/built/tailwind.css">>], Rows),
        Rows = lists:sort(fun([MethodA, PathA], [MethodB, PathB]) ->
            {PathA, MethodA} =< {PathB, MethodB} end, Rows),
        io:put_chars("Passed: real route inventory from the documentation app subfolder.\n"),
        [server(Root, Cli, Env, Flags) || Flags <- [[], ["--no-reload"], ["--no-browser-reload"]]]
    end),
    zev_headless_check:check(Root).

commands(Root, Cli, Work, Env) ->
    Repo = filename:join(Work, "shared repository"),
    [zev_tool_files:copy(filename:join(Root, Name), filename:join(Repo, Name)) ||
        Name <- ["apps/zev_cli", "docs/site", "bin", "rebar.config"]],
    App = filename:join(Repo, "docs/site"),
    Bin = filename:join(Work, "fake bin"),
    Capture = filename:join(Work, "command.json"),
    Fake = filename:join(Bin, "rebar3"),
    ok = zev_tool_files:write(Fake, fake_rebar()),
    ok = file:change_mode(Fake, 8#755),
    FakeEnv = [{"PATH", Bin ++ ":" ++ os:getenv("PATH")}, {"ZEV_COMMAND_CAPTURE", Capture} | Env],
    [begin
        run([Cli, Command], filename:join(App, "src"), FakeEnv),
        #{<<"cwd">> := Cwd, <<"args">> := Args} = recorded(Capture),
        Cwd = unicode:characters_to_binary(Repo),
        Args = Expected
    end || {Command, Expected} <- [{"build", [<<"compile">>]}, {"test", [<<"eunit">>]},
        {"release", [<<"as">>, <<"prod">>, <<"release">>]}]],
    [begin
        run([Cli, "server", "--port", "4321" | Flags], filename:join(App, "src"), FakeEnv),
        #{<<"cwd">> := Cwd, <<"args">> := Args, <<"port">> := <<"4321">>} = recorded(Capture),
        Cwd = unicode:characters_to_binary(Repo),
        [<<"shell">>, <<"--apps">>, <<"zev">>, <<"--eval">>, Evaluation] = Args,
        true = contains(Evaluation, <<"application:set_env(zev, development_server, true)">>),
        true = contains(Evaluation, <<"application:ensure_all_started(zev_docs)">>),
        case Flags of
            ["--no-reload"] -> false = contains(Evaluation, <<"zev_dev:start">>);
            _ ->
                true = contains(Evaluation, <<"zev_dev:start(zev_docs,">>),
                true = contains(Evaluation, unicode:characters_to_binary(Repo)),
                true = contains(Evaluation, <<"source_dir =>">>),
                true = contains(Evaluation, unicode:characters_to_binary(App)),
                Expected = case Flags of [] -> <<"true">>; _ -> <<"false">> end,
                Normalized = re:replace(Evaluation, <<"\\s+">>, <<" ">>, [global, {return, binary}]),
                true = contains(Normalized, <<"browser_reload => ", Expected/binary>>)
        end
    end || Flags <- [[], ["--no-reload"], ["--no-browser-reload"]]],
    %% Published CLIs invoke project launchers with escript, regardless of shebang.
    Legacy = ["escript", filename:join(App, "bin/zev")],
    run(Legacy ++ ["server", "--port", "4322", "--no-reload"], filename:join(App, "src"), FakeEnv),
    #{<<"cwd">> := LegacyCwd, <<"args">> := [<<"shell">>, <<"--apps">>, <<"zev">>, <<"--eval">>, _],
        <<"port">> := <<"4322">>} = recorded(Capture),
    LegacyCwd = unicode:characters_to_binary(Repo),
    {23, _} = zev_tool_process:run(Legacy ++ ["build"], #{cwd => App,
        env => [{"ZEV_TEST_EXIT", "23"} | FakeEnv]}, 10000),
    {23, _} = zev_tool_process:run([Cli, "build"], #{cwd => App,
        env => [{"ZEV_TEST_EXIT", "23"} | FakeEnv]}, 10000),
    Source = filename:join(App, "src/zev_docs.erl"),
    Original = zev_tool_files:read(Source),
    run([Cli, "g", "page", "cli_probe", "--dry-run"], filename:join(App, "src"), FakeEnv),
    Original = zev_tool_files:read(Source),
    false = filelib:is_file(filename:join(App, "src/zev_docs_cli_probe_page.erl")),
    run([Cli, "g", "page", "cli_probe"], filename:join(App, "src"), FakeEnv),
    [true = filelib:is_file(filename:join(App, Name)) || Name <-
        ["src/zev_docs_cli_probe_page.erl", "priv/views/cli_probe.mustache", "test/zev_docs_cli_probe_page_tests.erl"]],
    true = contains(zev_tool_files:read(Source), <<"zev_view:page(zev_docs_cli_probe_page)">>),
    false = filelib:is_dir(filename:join(Repo, "src")),
    false = filelib:is_dir(filename:join(Repo, "priv")),
    run([filename:join(Root, "bin/zev"), "new", "standalone_app"], Work, FakeEnv),
    Standalone = filename:join(Work, "standalone_app"),
    <<"standalone_app\n">> = zev_tool_files:read(filename:join(Standalone, ".zev")),
    run([filename:join(Root, "bin/zev"), "server", "--no-reload"], filename:join(Standalone, "src"), FakeEnv),
    #{<<"cwd">> := Cwd, <<"args">> := [<<"shell">>, <<"--apps">>, <<"zev">>, <<"--eval">>, StandaloneEval]} = recorded(Capture),
    Cwd = unicode:characters_to_binary(Standalone),
    true = contains(StandaloneEval, <<"application:ensure_all_started(standalone_app)">>),
    io:put_chars("Passed: command roots, app selection, flags, exit status, and generation.\n").

server(Root, Cli, Env, Flags) ->
    Port = zev_tool_http:free_port(),
    Process = zev_tool_process:start([Cli, "server", "--port", integer_to_list(Port) | Flags],
        #{cwd => filename:join(Root, "docs/site/src"), env => Env, pty => true}),
    Client = zev_tool_http:open(zev_docs_cli),
    Request = {"http://127.0.0.1:" ++ integer_to_list(Port) ++ "/docs/how-it-works", []},
    try
        zev_tool_process:until(Process, fun(_) ->
            case zev_tool_http:request(Client, get, Request, []) of
                {ok, {{_, 200, _}, _, Body}} -> contains(Body, <<"How the parts fit together">>);
                _ -> false
            end
        end, 60000),
        Watching = not lists:member("--no-reload", Flags),
        #{output := Output} = case Watching of
            true -> zev_tool_process:until(Process, fun(#{output := O}) ->
                contains(O, <<"Ze'ev dev: watching">>) end, 60000);
            false -> zev_tool_process:snapshot(Process)
        end,
        Watching = contains(Output, <<"Ze'ev dev: watching">>),
        case Watching of true -> true = contains(Output, unicode:characters_to_binary(filename:join(Root, "docs/site"))); false -> ok end,
        {ok, {{_, 200, _}, _, Body}} = zev_tool_http:request(Client, get, Request, []),
        BrowserReload = Watching andalso not lists:member("--no-browser-reload", Flags),
        BrowserReload = contains(Body, <<"/_zev/dev/">>),
        ok = zev_tool_process:send(Process, <<"q().\n">>),
        #{status := 0} = zev_tool_process:until(Process, fun(#{status := S}) -> S =/= running end, 10000),
        io:format("Passed: real documentation server ~p, response, and q().~n", [Flags])
    after zev_tool_http:close(Client), zev_tool_process:stop(Process) end.

run(Command, Cwd, Env) ->
    case zev_tool_process:run(Command, #{cwd => Cwd, env => Env}, 180000) of
        {0, Output} -> Output;
        {Status, Output} -> error({command_failed, Command, Status, Output})
    end.
recorded(Path) -> json:decode(zev_tool_files:read(Path)).
contains(Bytes, Text) -> binary:match(Bytes, Text) =/= nomatch.
fake_rebar() ->
    <<"#!/usr/bin/env escript\n-mode(compile).\nmain(Args) ->\n"
      " {ok, Cwd} = file:get_cwd(),\n"
      " Port = case os:getenv(\"PORT\") of false -> null; P -> list_to_binary(P) end,\n"
      " Capture = #{cwd => unicode:characters_to_binary(Cwd),\n"
      "   args => [unicode:characters_to_binary(A) || A <- Args], port => Port},\n"
      " ok = file:write_file(os:getenv(\"ZEV_COMMAND_CAPTURE\"), json:encode(Capture)),\n"
      " Status = case os:getenv(\"ZEV_TEST_EXIT\") of false -> 0; S -> list_to_integer(S) end,\n"
      " halt(Status).\n">>.
