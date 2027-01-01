%% Execute the application's canonical sign-in guide in independent consumers.
-module(zev_auth_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    ct:pal("~ts", [zev_tool_browser:run(Root, "passkey_client_test.ts", ["-A"], Root, [], 180000)]),
    Local = zev_tool_release:environment(zev_tool_guide:fixture(Root, Work, "Authentication Guide Test")),
    Env = [{"PATH", zev_tool_registry:source(Root, Local, "bin") ++ ":" ++ os:getenv("PATH")} | passwords(Local)],
    Generate = filename:join(Work, "generate.sh"),
    ok = zev_tool_files:write(Generate, ["set -eu\n", sample(Root, "private_resource_generate")]),
    run(["sh", Generate], Work, Env),
    App = filename:join(Work, "tasknotes"), Cli = filename:join(App, "bin/zev"),
    prepare(Root, App),
    %% Generation bootstraps the app. Discard beams before copying same-second edits.
    run(["rebar3", "clean"], App, Env),
    run(["rebar3", "as", "test", "clean"], App, Env),
    run([Cli, "build"], App, Env), run([Cli, "test"], App, Env),
    Packages = zev_tool_distribution:packages(),
    zev_tool_distribution:closure(App, lists:usort(["tasknotes" |
        lists:append([maps:get(Name, Packages) || Name <-
            ["zev", "zev_cli", "zev_dev", "zev_sqlite", "zev_session", "zev_csrf"]])])),
    false = filelib:is_dir(filename:join(App, "data")),
    setup(Root, App, Env),
    Port = zev_tool_http:free_port(), Base = base(Port),
    RuntimeEnv = [{"APP_ORIGIN", Base}, {"PORT", integer_to_list(Port)} | Env],
    Start = fun() -> zev_tool_process:start([Cli, "server", "--port", integer_to_list(Port), "--no-reload"],
        #{cwd => App, env => RuntimeEnv, pty => true}) end,
    journeys(Root, App, Work, RuntimeEnv, Base, Start, fun zev_tool_process:quit/1,
        "development memory", false),
    release(Root, Work, App, Env, false),
    enable_durable(Root, App),
    run(["rebar3", "clean"], App, Env),
    run(["rebar3", "as", "test", "clean"], App, Env),
    run([Cli, "build"], App, Env), run([Cli, "test"], App, Env),
    zev_tool_distribution:closure(App, lists:usort(["tasknotes" |
        lists:append([maps:get(Name, Packages) || Name <-
            ["zev", "zev_cli", "zev_dev", "zev_sqlite", "zev_session",
             "zev_session_mnesia", "zev_csrf"]])])),
    install_durable(Root, App, Env),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    journeys(Root, App, Work, RuntimeEnv, Base, Start, fun zev_tool_process:quit/1,
        "development durable", true),
    release(Root, Work, App, Env, true),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    ct:pal("Passed: canonical real credentials in a fresh app; public home, browser ownership, "
        "forgery, CSRF, logout/replay, memory-session expiry, durable accounts/records, "
        "durable sign-in through restarts and logout through a crash, "
        "and source-hidden relocated releases.")
end).

enable_durable(Root, App) ->
    Rebar = filename:join(App, "rebar.config"),
    [Dependency] = terms(<< (sample(Root, "private_resource_durable_dependency"))/binary, ".">>),
    ok = zev_tool_files:write(Rebar, [io_lib:format("~tp.~n", [Term]) || Term <-
        [case Term of {deps, Deps} -> {deps, [Dependency | Deps]}; Other -> Other end ||
            Term <- terms(zev_tool_files:read(Rebar))]]),
    Application = filename:join(App, "src/tasknotes.app.src"),
    [{application, tasknotes, Properties}] = terms(zev_tool_files:read(Application)),
    Apps = proplists:get_value(applications, Properties),
    ok = zev_tool_files:write(Application, io_lib:format("~tp.~n", [{application, tasknotes,
        lists:keyreplace(applications, 1, Properties, {applications, Apps ++ [zev_session_mnesia]})}])),
    Module = filename:join(App, "src/tasknotes.erl"),
    ok = zev_tool_files:replace(Module, ~"store => memory,",
        sample(Root, "private_resource_durable_store")),
    ok = zev_tool_files:replace(Module,
        ~"children() -> [zev_pool:child_spec(tasknotes_db, tasknotes_db:options())].",
        sample(Root, "private_resource_durable_children")).

install_durable(Root, App, Env) ->
    Command = string:lexemes(binary_to_list(string:trim(sample(Root, "private_resource_operator_shell"))), " "),
    Shell = zev_tool_process:start(Command, #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_process:output(Shell, ~"Eshell", 90000),
        install_durable(Root, Shell),
        zev_tool_process:quit(Shell)
    after zev_tool_process:stop(Shell) end.

install_durable(Root, Shell) ->
    Code = zev_tool_guide:expression(Root, "private_resource_durable_install"),
    ok = zev_tool_process:send(Shell, <<Code/binary, ", io:format(\"~nDURABLE_INSTALLED~n\").\n">>),
    zev_tool_process:output(Shell, ~B"[\r\n]DURABLE_INSTALLED\r?\n", 30000), ok.

prepare(Root, App) ->
    Rebar = filename:join(App, "rebar.config"),
    %% Newer generators already install these packages; the canonical manual
    %% declarations remain useful for the guide's older supported CLI.
    [{deps, Required}] = terms(["{deps, [", sample(Root, "private_resource_dependencies"), "]}."]),
    Existing = proplists:get_value(deps, terms(zev_tool_files:read(Rebar))),
    Missing = [Dep || {Name, _} = Dep <- Required, not lists:keymember(Name, 1, Existing)],
    case Missing of
        [] -> ok;
        _ -> ok = zev_tool_files:replace(Rebar, ~"{deps, [", ["{deps, [\n",
            lists:join(",\n", [io_lib:format("~tp", [Dep]) || Dep <- Missing]), ","])
    end,
    merge_rebar(Rebar, sample(Root, "private_resource_rebar")),
    Manifest = filename:join(App, "src/tasknotes.app.src"),
    [{application, tasknotes, Properties}] = terms(zev_tool_files:read(Manifest)),
    [Applications] = terms([sample(Root, "private_resource_applications"), "."]),
    ok = zev_tool_files:write(Manifest, io_lib:format("~tp.~n", [{application, tasknotes,
        lists:keyreplace(applications, 1, Properties, {applications, Applications})}])),
    zev_tool_guide:copy_samples(Root, App, [
        {"private_resource_app", "src/tasknotes.erl"},
        {"private_resource_db", "src/tasknotes_db.erl"},
        {"private_resource_model", "src/tasknotes_todo.erl"},
        {"private_resource_accounts", "src/tasknotes_accounts.erl"},
        {"private_resource_password", "src/tasknotes_password.erl"},
        {"private_resource_auth", "src/tasknotes_auth.erl"},
        {"private_resource_login", "src/tasknotes_login_page.erl"},
        {"private_resource_login_template", "priv/views/login.mustache"},
        {"private_resource_logout", "src/tasknotes_logout.erl"},
        {"private_resource_ownership", "src/tasknotes_todo_page.erl"},
        {"private_resource_test_db", "test/tasknotes_test_db.erl"},
        {"private_resource_tests", "test/tasknotes_auth_tests.erl"},
        {"private_resource_accounts_tests", "test/tasknotes_accounts_tests.erl"},
        {"private_resource_logout_tests", "test/tasknotes_logout_tests.erl"},
        {"private_resource_config", "config/sys.config"}]),
    ok = zev_tool_files:write(filename:join(App, "test/owned_resource_template_tests.erl"),
        zev_tool_files:read(filename:join(Root, "scripts/fixtures/owned_resource_template_tests.erl"))),
    [ok = file:delete(filename:join(App, "test/" ++ Name)) || Name <-
        ["tasknotes_todo_tests.erl", "tasknotes_todo_page_tests.erl"]],
    Index = filename:join(App, "priv/views/todo/index.mustache"),
    ok = zev_tool_files:write(Index, [sample(Root, "private_resource_logout_form"), zev_tool_files:read(Index)]),
    Ignore = filename:join(App, ".gitignore"),
    ok = zev_tool_files:write(Ignore, [zev_tool_files:read(Ignore), "\ndata/\n"]).

%% The guide replaces complete shell/relx terms, retaining all other settings.
merge_rebar(Path, Fragment) ->
    Terms = terms(Fragment),
    Existing = terms(zev_tool_files:read(Path)),
    Keys = [element(1, Term) || Term <- Terms],
    zev_tool_files:write(Path, [io_lib:format("~tp.~n", [Term]) || Term <-
        [Term || Term <- Existing, not lists:member(element(1, Term), Keys)] ++ Terms]).

terms(Bytes) ->
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Bytes)),
    terms(Tokens, [], []).
terms([], [], Acc) -> lists:reverse(Acc);
terms([{dot, _} = Dot | Rest], Current, Acc) ->
    {ok, Term} = erl_parse:parse_term(lists:reverse([Dot | Current])),
    terms(Rest, [], [Term | Acc]);
terms([Token | Rest], Current, Acc) -> terms(Rest, [Token | Current], Acc).

setup(Root, App, Env) ->
    Command = string:lexemes(binary_to_list(string:trim(sample(Root, "private_resource_operator_shell"))), " "),
    Shell = zev_tool_process:start(Command, #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_process:output(Shell, ~"Eshell", 90000),
        %% Reject an incompatible terminal before reading or saving a password.
        ok = zev_tool_process:send(Shell, iolist_to_binary("Encoding = proplists:get_value(encoding, io:getopts()), "
            "ok = io:setopts([{encoding, latin1}]), "
            "{error, unicode_terminal_required} = tasknotes_accounts:create_prompt(~\"alice\"), "
            "ok = io:setopts([{encoding, Encoding}]), io:format(\"~nUTF8_GUARD_PASSED~n\").\n")),
        zev_tool_process:output(Shell, ~B"[\r\n]UTF8_GUARD_PASSED\r?\n", 30000),
        operator(Root, Shell, Env), zev_tool_process:quit(Shell)
    after zev_tool_process:stop(Shell) end.

journeys(Root, App, Work, Env, Base, Start, Stop, Phase, Durable) ->
    State = filename:join(Work, Phase ++ " browser state"),
    [begin
        Server = Start(), Client = zev_tool_http:open(zev_auth_probe),
        try
            zev_tool_guide:serving(Server, Client, Base, "/login", ~"Sign in"),
            ct:pal("~ts", [zev_tool_browser:run(Root, "auth_test.ts", ["-A"], App,
                [{"ZEV_TEST_BASE", Base}, {"ZEV_AUTH_MODE", Mode}, {"ZEV_AUTH_STATE", State},
                 {"ZEV_AUTH_DURABLE", case Durable of true -> "1"; false -> "0" end} | Env], 180000)]),
            case Durable andalso Mode =:= "restart" andalso Phase =:= "release durable" of
                true ->
                    ok = zev_tool_process:signal(Server, 9),
                    #{status := {signal, sigkill, _}} = zev_tool_process:until(Server,
                        fun(#{status := S}) -> S =/= running end, 10000);
                false -> Stop(Server)
            end,
            #{output := Output} = zev_tool_process:snapshot(Server),
            no_credentials(Output, Env, State)
        after zev_tool_process:stop(Server), zev_tool_http:close(Client) end
    end || Mode <- case Durable of true -> ["journey", "restart", "revoked"];
        false -> ["journey", "restart"] end].

%% Browser state is disposable; use it to check that logs did not expose cookies.
no_credentials(Output, Env, State) ->
    Passwords = [list_to_binary(proplists:get_value(Key, Env)) || Key <-
        ["ZEV_AUTH_ALICE_PASSWORD", "ZEV_AUTH_BOB_PASSWORD"]],
    Cookies = lists:append([begin
        {ok, Bytes} = file:read_file(Path),
        [maps:get(~"cookie", Record) || Record <- maps:values(json:decode(Bytes))]
    end || Path <- filelib:wildcard(filename:join(State, "*.json"))]),
    Values = [begin [_, Value] = binary:split(string:trim(Pair), ~"="), Value end ||
        Cookie <- Cookies, Pair <- binary:split(Cookie, ~";", [global])],
    [nomatch = binary:match(Output, Secret) || Secret <-
        [~"tasknotes-pbkdf2-sha256$" | Passwords ++ Values]], ok.

release(Root, Work, App, Env, Durable) ->
    Suffix = case Durable of true -> "durable"; false -> "memory" end,
    Node = "tasknotes_auth_" ++ Suffix ++ "_" ++ os:getpid(),
    VmArgs = filename:join(App, "config/vm.args"),
    OriginalVmArgs = zev_tool_files:read(VmArgs),
    ok = zev_tool_files:replace(VmArgs, ~"tasknotes@localhost", Node ++ "@localhost"),
    Snippet = case Durable of true -> "private_resource_durable_release";
        false -> "private_resource_release" end,
    [Build | SetupLines] = binary:split(string:trim(sample(Root, Snippet)), ~"\n", [global]),
    BuildScript = filename:join(Work, "build release.sh"),
    ok = zev_tool_files:write(BuildScript, ["set -eu\n", Build, "\n"]),
    run(["sh", BuildScript], App, Env),
    Release = filename:join(Work, "relocated auth release " ++ Suffix), Hidden = App ++ " hidden",
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/tasknotes"), Release, fun(_) -> false end),
    ok = file:rename(App, Hidden),
    try
        %% Prepare a fresh private SQLite file outside the source tree.
        Port = zev_tool_http:free_port(), Base = base(Port),
        Config = filename:join(Release, "config/release.config"),
        %% The original generated working directory already has config/.
        ok = filelib:ensure_dir(Config),
        ReleaseEnv = [{"APP_ORIGIN", Base}, {"PORT", integer_to_list(Port)},
            {"RELX_CONFIG_PATH", Config} | proplists:delete("RELX_CONFIG_PATH", Env)],
        Launcher = filename:join(Release, "bin/tasknotes"),
        %% Execute the displayed mkdir/printf/export commands from the relocated
        %% working directory; only the packaged launcher's location changes.
        [Clean | ReverseConfig] = lists:reverse(SetupLines),
        ConsoleScript = filename:join(Work, "release operator.sh"),
        ok = zev_tool_files:write(ConsoleScript, ["set -eu\n",
            lists:join(~"\n", lists:reverse(ReverseConfig)), "\nexec ",
            relocated_command(Clean), "\n"]),
        Shell = zev_tool_process:start(["sh", ConsoleScript], #{cwd => Release, env => ReleaseEnv, pty => true}),
        try
            zev_tool_process:output(Shell, ~"Eshell", 30000),
            zev_tool_release:identity(Launcher, Release, ReleaseEnv, Shell, Node),
            Bootstrap = zev_tool_guide:expression(Root, "private_resource_release_bootstrap"),
            ok = zev_tool_process:send(Shell, <<Bootstrap/binary,
                ", io:format(\"~nAUTH_RELEASE_BOOTSTRAPPED~n\").\n">>),
            zev_tool_process:output(Shell, ~B"[\r\n]AUTH_RELEASE_BOOTSTRAPPED\r?\n", 30000),
            operator(Root, Shell, ReleaseEnv),
            case Durable of true -> install_durable(Root, Shell); false -> ok end,
            zev_tool_process:quit(Shell)
        after zev_tool_process:stop(Shell) end,
        case Durable of
            true ->
                true = filelib:is_regular(filename:join([Work, "tasknotes-persistent", "tasknotes.sqlite3"])),
                true = filelib:is_regular(filename:join([Work, "tasknotes-persistent", "schema.DAT"])),
                false = filelib:is_regular(filename:join([Release, "data", "development", "schema.DAT"]));
            false -> ok
        end,
        Start = fun() ->
            Serve = filename:join(Work, "serve release.sh"),
            ok = zev_tool_files:write(Serve, ["set -eu\nexec ",
                relocated_command(string:trim(sample(Root, "private_resource_release_serve"))), "\n"]),
            Server = zev_tool_process:start(["sh", Serve], #{cwd => Release, env => ReleaseEnv}),
            try
                zev_tool_process:output(Server, ~"tasknotes is ready", 90000),
                zev_tool_release:identity(Launcher, Release, ReleaseEnv, Server, Node), Server
            catch Class:Reason:Stack -> zev_tool_process:stop(Server), erlang:raise(Class, Reason, Stack) end
        end,
        Stop = fun(Server) -> zev_tool_release:identity(Launcher, Release, ReleaseEnv, Server, Node),
            zev_tool_release:stop(Launcher, Release, ReleaseEnv, Server) end,
        journeys(Root, Release, Work, ReleaseEnv, Base, Start, Stop, "release " ++ Suffix, Durable)
    after
        ok = file:rename(Hidden, App),
        ok = zev_tool_files:write(VmArgs, OriginalVmArgs)
    end.

relocated_command(Command) ->
    binary:replace(Command, ~"_build/prod/rel/tasknotes/bin/tasknotes", ~"bin/tasknotes").

operator(Root, Shell, Env) ->
    Marker = "AUTH_GUIDE_" ++ integer_to_list(erlang:unique_integer([positive])),
    Code = zev_tool_guide:expression(Root, "private_resource_setup"),
    ok = zev_tool_process:send(Shell, iolist_to_binary([Code, ", io:format(\"~n", Marker, "~n\").\n"])),
    [begin
        zev_tool_process:output(Shell, ["Password for ", User, ": "], 90000),
        ok = zev_tool_process:send(Shell, iolist_to_binary([proplists:get_value(Key, Env), "\n"]))
    end || {User, Key} <- [{"alice", "ZEV_AUTH_ALICE_PASSWORD"}, {"bob", "ZEV_AUTH_BOB_PASSWORD"}]],
    #{output := Output} = zev_tool_process:output(Shell, ["[\r\n]", Marker, "\r?\n"], 90000),
    [nomatch = binary:match(Output, list_to_binary(proplists:get_value(Key, Env))) || Key <-
        ["ZEV_AUTH_ALICE_PASSWORD", "ZEV_AUTH_BOB_PASSWORD"]], ok.

passwords(Env) -> [{"ZEV_AUTH_ALICE_PASSWORD", "Alice keeps a private notebook"},
    {"ZEV_AUTH_BOB_PASSWORD", "Bob keeps a different notebook"} | Env].
sample(Root, Name) -> zev_tool_guide:sample(Root, Name).
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Command, Cwd, Env) -> zev_tool_distribution:run(Command, Cwd, Env, 180000).
