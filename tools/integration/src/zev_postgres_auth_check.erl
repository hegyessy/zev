%% Execute the private PostgreSQL guide against an explicitly owned TLS fixture.
-module(zev_postgres_auth_check).
-export([check/2]).

check(Root, FixtureEnv) -> zev_tool_files:temporary(fun(Work) ->
    Local = zev_tool_release:environment(zev_tool_guide:fixture(Root, Work, "PostgreSQL Private Notes Check")),
    RuntimeFixture = [Pair || {Name, _} = Pair <- FixtureEnv,
        lists:member(Name, ["ZEV_PG_HOST", "ZEV_PG_PORT", "ZEV_PG_DATABASE", "ZEV_PG_USERNAME",
            "ZEV_PG_PASSWORD", "ZEV_PG_CA", "ZEV_PG_TEST_DATABASE"])],
    Env = [{"PATH", zev_tool_registry:source(Root, Local, "bin") ++ ":" ++ os:getenv("PATH")},
        {"ZEV_AUTH_ALICE_PASSWORD", "Alice keeps a private notebook"},
        {"ZEV_AUTH_BOB_PASSWORD", "Bob keeps a different notebook"} | RuntimeFixture ++ Local],
    Version = zev_tool_distribution:metadata(Root, ["--current"], Env),
    script(Root, "postgres_private_generate", filename:join(Work, "generate.sh"), Work, Env),
    App = filename:join(Work, "tasknotes"), Cli = filename:join(App, "bin/zev"),
    prepare(Root, App),
    run(["rebar3", "clean"], App, Env), run(["rebar3", "as", "test", "clean"], App, Env),
    run([Cli, "build"], App, Env),
    migrate(Root, App, Env, FixtureEnv),
    run([Cli, "test"], App, Env),
    Packages = zev_tool_distribution:packages(),
    ok = zev_tool_distribution:closure(App, lists:usort(["tasknotes" |
        lists:append([maps:get(Name, Packages) || Name <-
            ["zev", "zev_cli", "zev_dev", "zev_postgres", "zev_session", "zev_csrf"]])])),
    zev_tool_distribution:locked(App, Version),
    false = filelib:is_dir(filename:join(App, "data")),
    setup(Root, App, Env),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    Port = zev_tool_http:free_port(), Base = base(Port),
    RuntimeEnv = [{"APP_ORIGIN", Base}, {"PORT", integer_to_list(Port)} | Env],
    Start = fun() -> zev_tool_process:start([Cli, "server", "--port", integer_to_list(Port), "--no-reload"],
        #{cwd => App, env => RuntimeEnv, pty => true}) end,
    State = filename:join(Work, "development browser state"),
    journeys(Root, App, RuntimeEnv, Base, State, Start, fun zev_tool_process:quit/1),
    outage(Root, RuntimeEnv, FixtureEnv, Base, Start),
    Model = filename:join(App, "src/tasknotes_todo.erl"),
    ok = zev_tool_files:replace(Model, ~"fields => #{", ~"fields => #{archived => boolean, "),
    run([Cli, "build"], App, Env),
    migrate(Root, App, Env, FixtureEnv),
    release(Root, Work, App, Env, State),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    io:format("Passed: generated PostgreSQL private notes; real sign-in/ownership, bounded outage recovery, "
        "additive migration, durable records/revisions and source-hidden relocated release.~n")
end).

prepare(Root, App) ->
    Rebar = filename:join(App, "rebar.config"),
    merge_rebar(Rebar, sample(Root, "postgres_private_dependencies")),
    Manifest = filename:join(App, "src/tasknotes.app.src"),
    [{application, tasknotes, Properties}] = terms(zev_tool_files:read(Manifest)),
    [Applications] = terms([sample(Root, "postgres_private_applications"), "."]),
    ok = zev_tool_files:write(Manifest, io_lib:format("~tp.~n", [{application, tasknotes,
        lists:keyreplace(applications, 1, Properties, {applications, Applications})}])),
    zev_tool_guide:copy_samples(Root, App, [
        {"private_resource_app", "src/tasknotes.erl"},
        {"postgres_private_db", "src/tasknotes_db.erl"},
        {"private_resource_model", "src/tasknotes_todo.erl"},
        {"private_resource_accounts", "src/tasknotes_accounts.erl"},
        {"private_resource_password", "src/tasknotes_password.erl"},
        {"private_resource_auth", "src/tasknotes_auth.erl"},
        {"private_resource_login", "src/tasknotes_login_page.erl"},
        {"private_resource_login_template", "priv/views/login.mustache"},
        {"private_resource_logout", "src/tasknotes_logout.erl"},
        {"private_resource_ownership", "src/tasknotes_todo_page.erl"},
        {"private_resource_tests", "test/tasknotes_auth_tests.erl"},
        {"postgres_private_test_db", "test/tasknotes_test_db.erl"},
        {"private_resource_accounts_tests", "test/tasknotes_accounts_tests.erl"},
        {"postgres_private_storage_tests", "test/tasknotes_postgres_tests.erl"},
        {"private_resource_logout_tests", "test/tasknotes_logout_tests.erl"}]),
    Index = filename:join(App, "priv/views/todo/index.mustache"),
    ok = zev_tool_files:write(Index, [sample(Root, "private_resource_logout_form"), zev_tool_files:read(Index)]),
    [ok = file:delete(filename:join(App, "test/" ++ Name)) || Name <-
        ["tasknotes_todo_tests.erl", "tasknotes_todo_page_tests.erl"]], ok.

%% Replace complete terms without disturbing the generated compiler settings.
merge_rebar(Path, Fragment) ->
    Terms = terms(Fragment), Keys = [element(1, Term) || Term <- Terms],
    zev_tool_files:write(Path, [io_lib:format("~tp.~n", [Term]) || Term <-
        [Term || Term <- terms(zev_tool_files:read(Path)), not lists:member(element(1, Term), Keys)] ++ Terms]).
terms(Bytes) ->
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Bytes)), terms(Tokens, [], []).
terms([], [], Acc) -> lists:reverse(Acc);
terms([{dot, _} = Dot | Rest], Current, Acc) ->
    {ok, Term} = erl_parse:parse_term(lists:reverse([Dot | Current])), terms(Rest, [], [Term | Acc]);
terms([Token | Rest], Current, Acc) -> terms(Rest, [Token | Current], Acc).

setup(Root, App, Env) ->
    Command = string:lexemes(binary_to_list(string:trim(sample(Root, "postgres_private_operator_shell"))), " "),
    Shell = zev_tool_process:start(Command, #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_process:output(Shell, ~"Eshell", 90000),
        %% Retry after a failed password validation without resetting saved data.
        ok = zev_tool_process:send(Shell,
            ~"{ok, []} = tasknotes_db:offline(fun zev_store:plan/1), {ok, <<\"alice\">>} = tasknotes_accounts:create_prompt(<<\"alice\">>).\n"),
        zev_tool_process:output(Shell, ~"Password for alice: ", 90000),
        ok = zev_tool_process:send(Shell, ~"short\n"),
        zev_tool_process:output(Shell, ~"exception error: no match", 90000),
        Code = zev_tool_guide:expression(Root, "postgres_private_setup"),
        ok = zev_tool_process:send(Shell, <<Code/binary, ", io:format(\"~nPG_ACCOUNTS_READY~n\").\n">>),
        [begin
            zev_tool_process:output(Shell, ["Password for ", User, ": "], 90000),
            ok = zev_tool_process:send(Shell, iolist_to_binary([proplists:get_value(Key, Env), "\n"]))
        end || {User, Key} <- [{"alice", "ZEV_AUTH_ALICE_PASSWORD"}, {"bob", "ZEV_AUTH_BOB_PASSWORD"}]],
        zev_tool_process:output(Shell, ~B"[\r\n]PG_ACCOUNTS_READY\r?\n", 90000),
        zev_tool_process:quit(Shell), no_credentials(Shell, Env, [])
    after zev_tool_process:stop(Shell) end.

journeys(Root, App, Env, Base, State, Start, Stop) ->
    [visit(Root, App, Env, Base, State, Mode, Start, Stop) || Mode <- ["journey", "restart"]], ok.
visit(Root, App, Env, Base, State, Mode, Start, Stop) ->
    Server = Start(), Client = zev_tool_http:open(zev_postgres_auth_probe),
    try
        zev_tool_guide:serving(Server, Client, Base, "/login", ~"Sign in"),
        io:format("~ts", [zev_tool_browser:run(Root, "auth_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_AUTH_MODE", Mode}, {"ZEV_AUTH_STATE", State},
             {"ZEV_AUTH_SEARCH", "true"} | Env], 180000)]),
        Stop(Server), no_credentials(Server, Env, filelib:wildcard(filename:join(State, "*.json")))
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

no_credentials(Process, Env, Paths) ->
    #{output := Output} = zev_tool_process:snapshot(Process),
    Cookies = lists:append([[maps:get(~"cookie", Record) || Record <- maps:values(json:decode(
        zev_tool_files:read(Path)))] || Path <- Paths]),
    Values = [begin [_, Value] = binary:split(string:trim(Pair), ~"="), Value end ||
        Cookie <- Cookies, Pair <- binary:split(Cookie, ~";", [global])],
    Secrets = [list_to_binary(proplists:get_value(Key, Env)) || Key <-
        ["ZEV_AUTH_ALICE_PASSWORD", "ZEV_AUTH_BOB_PASSWORD", "ZEV_PG_PASSWORD"]],
    [nomatch = binary:match(Output, Secret) || Secret <- [~"tasknotes-pbkdf2-sha256$" | Secrets ++ Values]], ok.

migrate(Root, App, Runtime, Env) ->
    Owner = proplists:get_value("ZEV_PG_MIGRATION_USERNAME", Env),
    Migration = lists:keystore("ZEV_PG_USERNAME", 1, Runtime, {"ZEV_PG_USERNAME", Owner}),
    [run(["bin/zev", "db", "setup", "--offline"], App,
        lists:keystore("ZEV_PG_DATABASE", 1, Migration, {"ZEV_PG_DATABASE", proplists:get_value(Key, Env)}))
        || Key <- ["ZEV_PG_DATABASE", "ZEV_PG_TEST_DATABASE"]],
    Path = filename:join(proplists:get_value("ZEV_PG_FIXTURE_PATH", Env), "private-notes-migration.sql"),
    ok = zev_tool_files:write(Path, ["SET ROLE tasknotes_migration;\n",
        sample(Root, "postgres_private_migration"), "\nRESET ROLE;\n"]),
    [run(["container", "exec", proplists:get_value("ZEV_PG_CONTAINER", Env), "psql", "-U", "postgres",
        "-d", proplists:get_value(Key, Env), "-v", "ON_ERROR_STOP=1",
        "-f", "/fixture/private-notes-migration.sql"], Root, []) ||
        Key <- ["ZEV_PG_DATABASE", "ZEV_PG_TEST_DATABASE"]], ok.

release(Root, Work, App, Env, DevelopmentState) ->
    Node = "tasknotes_pg_" ++ os:getpid(),
    ok = zev_tool_files:replace(filename:join(App, "config/vm.args"), ~"tasknotes@localhost", Node ++ "@localhost"),
    [Build, Console] = binary:split(string:trim(sample(Root, "postgres_private_release")), ~"\n", [global]),
    BuildScript = filename:join(Work, "build release.sh"),
    ok = zev_tool_files:write(BuildScript, ["set -eu\n", Build, "\n"]),
    run(["sh", BuildScript], App, Env),
    Release = filename:join(Work, "relocated private notes release"), Hidden = App ++ " hidden",
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/tasknotes"), Release, fun(_) -> false end),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port),
        ReleaseEnv = [{"APP_ORIGIN", Base}, {"PORT", integer_to_list(Port)} | Env],
        Launcher = filename:join(Release, "bin/tasknotes"),
        ConsoleScript = filename:join(Work, "release operator.sh"),
        ok = zev_tool_files:write(ConsoleScript, ["set -eu\nexec ", relocated(Console), "\n"]),
        Shell = zev_tool_process:start(["sh", ConsoleScript], #{cwd => Release, env => ReleaseEnv, pty => true}),
        try
            zev_tool_process:output(Shell, ~"Eshell", 90000),
            zev_tool_release:identity(Launcher, Release, ReleaseEnv, Shell, Node),
            Bootstrap = zev_tool_guide:expression(Root, "postgres_private_release_bootstrap"),
            ok = zev_tool_process:send(Shell, <<Bootstrap/binary,
                ", {ok, []} = tasknotes_db:offline(fun zev_store:plan/1), io:format(\"~nPG_RELEASE_CONNECTED~n\").\n">>),
            zev_tool_process:output(Shell, ~B"[\r\n]PG_RELEASE_CONNECTED\r?\n", 30000),
            zev_tool_process:quit(Shell), no_credentials(Shell, Env, [])
        after zev_tool_process:stop(Shell) end,
        Serve = filename:join(Work, "serve release.sh"),
        ok = zev_tool_files:write(Serve, ["set -eu\nexec ",
            relocated(string:trim(sample(Root, "private_resource_release_serve"))), "\n"]),
        Start = fun() ->
            Server = zev_tool_process:start(["sh", Serve], #{cwd => Release, env => ReleaseEnv}),
            try
                zev_tool_process:output(Server, ~"tasknotes is ready", 90000),
                zev_tool_release:identity(Launcher, Release, ReleaseEnv, Server, Node), Server
            catch Class:Reason:Stack -> zev_tool_process:stop(Server), erlang:raise(Class, Reason, Stack) end
        end,
        Stop = fun(Server) -> zev_tool_release:identity(Launcher, Release, ReleaseEnv, Server, Node),
            zev_tool_release:stop(Launcher, Release, ReleaseEnv, Server) end,
        %% Same accounts/database, including records and revisions saved before migration.
        visit(Root, Release, ReleaseEnv, Base, DevelopmentState, "restart", Start, Stop),
        journeys(Root, Release, ReleaseEnv, Base, filename:join(Work, "release browser state"), Start, Stop)
    after ok = file:rename(Hidden, App) end.

outage(Root, Env, FixtureEnv, Base, Start) ->
    Name = proplists:get_value("ZEV_PG_CONTAINER", FixtureEnv),
    Server = Start(), Client = zev_tool_http:open(zev_postgres_outage_probe),
    Anonymous = zev_tool_http:open(zev_postgres_outage_login),
    try
        zev_tool_guide:serving(Server, Client, Base, "/login", ~"Sign in"),
        Body = zev_tool_http:get(Client, Base ++ "/login"),
        {match, [Token]} = re:run(Body, ~B|name="csrf" value="([^"]+)"|, [{capture, [1], binary}]),
        Login = fun() -> zev_tool_http:post_form(Client, Base ++ "/login",
            [{~"csrf", Token}, {~"username", ~"alice"},
             {~"password", list_to_binary(proplists:get_value("ZEV_AUTH_ALICE_PASSWORD", Env))}],
            [{"origin", Base}], []) end,
        %% HTTP can be ready while the supervised connections are establishing.
        zev_tool_process:until(Server, fun(_) ->
            case Login() of
                {ok, {{_, 303, _}, _, _}} -> true;
                {ok, {{_, 503, _}, _, _}} -> false;
                Other -> error({unexpected_sign_in_response, Other})
            end
        end, 30000),
        TodoToken = csrf(zev_tool_http:get(Client, Base ++ "/todos")),
        LoginToken = csrf(zev_tool_http:get(Anonymous, Base ++ "/login")),
        run(["container", "stop", Name], Root, []),
        try
            {ok, {{_, 503, _}, _, _}} = zev_tool_http:request(Client, get,
                {Base ++ "/todos", []}, [{timeout, 12000}]),
            {ok, {{_, 200, _}, _, _}} = zev_tool_http:request(Client, get, {Base ++ "/", []}, []),
            {ok, {{_, 503, _}, _, _}} = zev_tool_http:post_form(Anonymous, Base ++ "/login",
                [{~"csrf", LoginToken}, {~"username", ~"alice"},
                 {~"password", list_to_binary(proplists:get_value("ZEV_AUTH_ALICE_PASSWORD", Env))}],
                [{"origin", Base}], [{timeout, 12000}]),
            {ok, {{_, 503, _}, _, _}} = zev_tool_http:post_form(Client, Base ++ "/todos",
                [{~"csrf", TodoToken}, {~"title", ~"Unavailable write"}, {~"completed", ~"false"}],
                [{"origin", Base}], [{timeout, 12000}]),
            io:format("Passed: database outage reads, writes and sign-in return bounded 503; public home remains available.~n")
        after run(["container", "start", Name], Root, []) end,
        zev_tool_guide:serving(Server, Client, Base, "/todos", ~"Alice private"),
        zev_tool_process:quit(Server), no_credentials(Server, Env, [])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client), zev_tool_http:close(Anonymous) end.

csrf(Body) ->
    {match, [Token]} = re:run(Body, ~B|name="csrf" value="([^"]+)"|, [{capture, [1], binary}]), Token.
relocated(Command) ->
    binary:replace(Command, ~"_build/prod/rel/tasknotes/bin/tasknotes", ~"bin/tasknotes").

script(Root, Name, Path, Cwd, Env) ->
    ok = zev_tool_files:write(Path, ["set -eu\n", sample(Root, Name)]), run(["sh", Path], Cwd, Env).
sample(Root, Name) -> zev_tool_guide:sample(Root, Name).
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Command, Cwd, Env) -> zev_tool_distribution:run(Command, Cwd, Env, 300000).
