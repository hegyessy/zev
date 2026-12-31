%% Provider-free verification of the installed private-todo recipe.
-module(zev_supabase_setup_check).
-include_lib("kernel/include/file.hrl").
-export([check/1, runtime_version/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = setup_environment(zev_tool_release:environment(
        zev_tool_guide:fixture(Root, Work, "Supabase setup check"))),
    Version = runtime_version(Root),
    Bundle = filename:join(Work, "installed CLI"),
    run([zev_tool_registry:source(Root, Env, "scripts/package_cli.sh"), Bundle], Work, Env),
    Cli = filename:join(Bundle, "bin/zev"),
    [verify(Root, Work, Cli, Env, Version, Mode) || Mode <- [supabase, local]],
    release_prepared(Root, Work),
    ct:pal("Passed: installed Supabase/Tailwind recipes, account-form CSS, source-free release assets, canonical files, private .env setup plans, repeatable durable session installation, preserved keys, fail-closed startup and immutable runtime pins.")
end).

release_prepared(Root, Work) ->
    ReleaseWork = filename:join(Work, "release prepared"),
    ok = file:make_dir(ReleaseWork),
    Env0 = setup_environment(zev_tool_release:environment(
        zev_tool_guide:fixture(Root, ReleaseWork, "Supabase release setup check"))),
    Env = case test_compiler(Root, Env0) of
        undefined -> Env0;
        Compiler -> lists:keystore("ZEV_TAILWIND_TEST_COMPILER", 1, Env0,
            {"ZEV_TAILWIND_TEST_COMPILER", Compiler})
    end,
    Repo = filename:join(ReleaseWork, "repository"),
    Current = zev_tool_distribution:metadata(Root, ["--current"], Env),
    Next = zev_tool_distribution:metadata(Root, ["--next", binary_to_list(Current)], Env),
    zev_tool_distribution:metadata(Root, ["--root", Repo, "--version", binary_to_list(Next)], Env),
    Next = zev_tool_distribution:metadata(Root, ["--root", Repo, "--check"], Env),
    zev_tool_git:commit(Repo, Env, "Unpublished release preparation fixture"),
    ok = zev_tool_registry:publish(Repo),
    Bundle = filename:join(ReleaseWork, "installed CLI"),
    run([filename:join(Repo, "scripts/package_cli.sh"), Bundle], Repo, Env),
    [verify(Repo, ReleaseWork, filename:join(Bundle, "bin/zev"), Env, Next, Mode) ||
        Mode <- [supabase, local]],
    ct:pal("Passed: separately packaged release CLI quickstart in both modes; matching release tags and availability, without configuration or version edits.").

runtime_version(Root) ->
    {ok, [{tag, "v" ++ Version}]} = file:consult(filename:join(Root, "apps/zev_cli/priv/supabase/runtime-pin.term")),
    list_to_binary(Version).

verify(Root, Work, Cli, Env, Version, Mode) ->
    Name = "setup_notes_" ++ atom_to_list(Mode), App = filename:join(Work, Name),
    Flags = ["--tailwind"] ++ case Mode of supabase -> []; local -> ["--local-auth"] end,
    Command = [Cli, "new", Name, "--supabase" | Flags],
    [PreviewLine, CreateLine, CdLine, CopyLine] = binary:split(string:trim(
        zev_tool_guide:sample(Root, "supabase_quick_start")), ~"\n", [global]),
    Preview = quick_command(PreviewLine, Cli, Name, Flags),
    Command = quick_command(CreateLine, Cli, Name, Flags),
    PreviewOutput = run(Preview, Work, Env),
    true = binary:match(PreviewOutput, ~"tailwind.config") =/= nomatch,
    false = filelib:is_dir(App),
    run(Command, Work, Env),
    Follow = filename:join(Work, Name ++ " quick start.sh"),
    ok = zev_tool_files:write(Follow, ["set -eu\n", binary:replace(CdLine, ~"tasknotes", list_to_binary(Name)),
        "\n", CopyLine, "\n"]),
    run(["sh", Follow], Work, Env),
    ExampleBytes = zev_tool_files:read(filename:join(App, ".env.example")),
    ExampleBytes = zev_tool_files:read(filename:join(App, ".env")),
    ok = file:delete(filename:join(App, ".env")),
    canonical(Root, App, Name, Mode),
    %% An account-page utility must be discovered from the generated view;
    %% Tailwind is composed without rewriting framework dependency selections.
    ok = zev_tool_files:replace(filename:join(App, "priv/views/account.mustache"),
        ~"<form method=", ~"<form class=\"p-11\" method="),
    Account = filename:join(App, "priv/views/account.mustache"),
    ok = zev_tool_files:write(Account, [zev_tool_files:read(Account),
        ~"\n<span hidden class=\"border-0 no-underline\"></span>\n"]),
    Before = snapshot(App),
    fail(Command, Work, Env), Before = snapshot(App),
    %% Even a developer's changed file survives another attempted invocation.
    Custom = filename:join(App, "src/" ++ Name ++ "_config.erl"),
    ok = zev_tool_files:write(Custom, [zev_tool_files:read(Custom), "\n% My configuration\n"]),
    Changed = snapshot(App),
    fail(Command ++ ["--dry-run"], Work, Env), Changed = snapshot(App),
    fail(Command, Work, Env), Changed = snapshot(App),
    %% Existing destinations are rejected before writing any recipe files.
    Conflict = Name ++ "_conflict", ConflictApp = filename:join(Work, Conflict),
    ok = zev_tool_files:write(filename:join(ConflictApp, "keep.txt"), ~"My existing application\n"),
    Existing = snapshot(ConflictApp),
    fail([Cli, "new", Conflict, "--supabase" | Flags], Work, Env), Existing = snapshot(ConflictApp),
    zev_tool_git:run(["init", "-q"], App, Env),
    zev_tool_git:run(["check-ignore", ".env", ".env.production", "data/development/accounts"], App, Env),
    {1, _} = zev_tool_process:run(["git", "check-ignore", ".env.example"], #{cwd => App, env => Env}, 30000),
    ProjectCli = filename:join(App, "bin/zev"),
    ConfigBytes = zev_tool_files:read(filename:join(App, "rebar.config")),
    cache_compiler(Root, App, Env),
    run([ProjectCli, "build"], App, Env), run([ProjectCli, "test"], App, Env),
    availability(Root, App, Env),
    Packages = zev_tool_distribution:packages(),
    Names = ["zev", "zev_cli", "zev_dev", "zev_supabase", "zev_supabase_web", "zev_env", "zev_session", "zev_session_mnesia", "zev_csrf", "zev_tailwind"] ++
        case Mode of local -> ["zev_sqlite"]; supabase -> [] end,
    Expected = lists:usort([Name | lists:append([maps:get(N, Packages) || N <- Names])]),
    ok = zev_tool_distribution:closure(App, Expected),
    zev_tool_distribution:locked(App, Version),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    configuration(App, Name, Env),
    setup_journey(App, Name, Mode, ProjectCli, Env),
    run([ProjectCli, "test"], App, Env),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    ConfigBytes = zev_tool_files:read(filename:join(App, "rebar.config")),
    tailwind_release(Root, App, Name, Mode, Work, Env).

canonical(Root, App, Name, Mode) ->
    canonical_configuration(Root, App, Name, Mode),
    Pairs = [{"supabase_app", "src/" ++ Name ++ ".erl"},
        {"supabase_config", "src/" ++ Name ++ "_config.erl"},
        {"supabase_login", "src/" ++ Name ++ "_login_page.erl"},
        {"supabase_accounts_page", "src/" ++ Name ++ "_accounts_page.erl"},
        {"supabase_account_template", "priv/views/account.mustache"},
        {"supabase_login_template", "priv/views/login.mustache"},
        {"supabase_todos", "src/" ++ Name ++ "_todos.erl"},
        {"supabase_page", "src/" ++ Name ++ "_todo_page.erl"},
        {"supabase_index", "priv/views/todo/index.mustache"},
        {"supabase_tests", "test/" ++ Name ++ "_supabase_tests.erl"}] ++
        case Mode of supabase -> []; local -> [
            {"supabase_local_db", "src/" ++ Name ++ "_db.erl"},
            {"supabase_local_accounts", "src/" ++ Name ++ "_accounts.erl"},
            {"private_resource_password", "src/" ++ Name ++ "_password.erl"}] end,
    [begin
        Expected = renamed(zev_tool_guide:sample(Root, Snippet), Name),
        Expected = zev_tool_files:read(filename:join(App, Path))
    end || {Snippet, Path} <- Pairs],
    EnvSnippet = case Mode of supabase -> "supabase_env"; local -> "supabase_local_env" end,
    Example = zev_tool_guide:sample(Root, EnvSnippet),
    Example = zev_tool_files:read(filename:join(App, ".env.example")),
    Schema = zev_tool_guide:sample(Root, "supabase_schema"),
    [Schema] = [zev_tool_files:read(P) || P <- filelib:wildcard(filename:join(App, "**/*.sql"))].

canonical_configuration(Root, App, Name, Mode) ->
    Requirement = "~> " ++ binary_to_list(runtime_version(Root)),
    {ok, Rebar} = file:consult(filename:join(App, "rebar.config")),
    Dependencies = proplists:get_value(deps, Rebar),
    true = Dependencies =/= [],
    [begin
        {_, Requirement} = Entry
    end || Entry <- Dependencies],
    {ok, Evaluated} = file:script(filename:join(App, "rebar.config.script"), [{'CONFIG', Rebar}]),
    Effective = proplists:get_value(deps, Evaluated),
    [Tailwind = {zev_tailwind, Requirement}] =
        [Entry || {zev_tailwind, _} = Entry <- Effective],
    Effective = Dependencies ++ [Tailwind],
    [Applications] = terms(iolist_to_binary([zev_tool_guide:sample(Root, "supabase_applications"), "."])),
    {ok, [{application, _, Properties}]} = file:consult(filename:join(App, "src/" ++ Name ++ ".app.src")),
    Applications = proplists:get_value(applications, Properties),
    RebarSnippet = case Mode of supabase -> "supabase_rebar"; local -> "supabase_local_rebar" end,
    [begin Value = proplists:get_value(Key, Rebar) end || {Key, Value} <-
        terms(renamed(zev_tool_guide:sample(Root, RebarSnippet), Name))], ok.

cache_compiler(Root, App, Env) ->
    case test_compiler(Root, Env) of
        undefined -> ok;
        Compiler -> zev_tool_files:copy(Compiler,
            filename:join(App, "_build/tailwind/4.3.3/" ++ filename:basename(Compiler)))
    end.

test_compiler(Root, Env) ->
    case proplists:get_value("ZEV_TAILWIND_TEST_COMPILER", Env,
            os:getenv("ZEV_TAILWIND_TEST_COMPILER")) of
        Unset when Unset =:= false; Unset =:= "" ->
            case filelib:wildcard(filename:join(Root, "docs/site/_build/tailwind/4.3.3/tailwindcss-*")) of
                [] -> undefined;
                [First | _] -> First
            end;
        Path -> filename:absname(Path)
    end.

tailwind_release(Root, App, Name, Mode, Work, Env) ->
    CSS = zev_tool_files:read(filename:join(App, "priv/static/built/tailwind.css")),
    true = binary:match(CSS, ~".p-11") =/= nomatch,
    Layout = zev_tool_files:read(filename:join(App, "priv/views/layouts/site.mustache")),
    true = binary:match(Layout, ~"{{#asset}}built/tailwind.css{{/asset}}") =/= nomatch,
    run([filename:join(App, "bin/zev"), "release"], App, Env),
    Release = filename:join(App, "_build/prod/rel/" ++ Name),
    [] = filelib:wildcard(filename:join(Release, "lib/zev_tailwind-*")),
    false = filelib:is_file(filename:join(Release, "bin/tailwind")),
    [PackagedCSS] = filelib:wildcard(filename:join(Release,
        "lib/" ++ Name ++ "-*/priv/static/built/tailwind.css")),
    CSS = zev_tool_files:read(PackagedCSS),
    case Mode of
        local -> ok;
        supabase ->
            Relocated = filename:join(Work, Name ++ " source-free release"),
            ok = file:rename(Release, Relocated),
            ok = file:del_dir_r(App),
            serving_release(Root, Relocated, Name, CSS, Env)
    end.

serving_release(Root, Release, Name, CSS, Env) ->
    Port = zev_tool_http:free_port(),
    Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    Clean = lists:keystore("PATH", 1, Env, {"PATH", "/usr/bin:/bin"}),
    Runtime = [{"PORT", integer_to_list(Port)}, {"APP_ORIGIN", Base},
        {"SUPABASE_URL", "https://aaaaaaaaaaaaaaaaaaaa.supabase.co"},
        {"SUPABASE_PUBLISHABLE_KEY", "sb_publishable_fixture_never_print"},
        {"AUTH_MODE", "supabase"}, {"SESSION_STORE", "memory"},
        {"DEVELOPMENT_HTTP", "true"}],
    RuntimeEnv = lists:foldl(fun({Key, _} = Pair, Acc) -> lists:keystore(Key, 1, Acc, Pair) end,
        Clean, Runtime),
    Client = zev_tool_http:open(?MODULE),
    Server = zev_tool_process:start([filename:join(Release, "bin/" ++ Name), "foreground"],
        #{cwd => Release, env => RuntimeEnv}),
    try
        zev_tool_guide:serving(Server, Client, Base, "/register", ~"class=\"p-11\""),
        HTML = zev_tool_http:get(Client, Base ++ "/register"),
        true = binary:match(HTML, ~"href=\"/static/built/tailwind.css\"") =/= nomatch,
        {ok, {{_, 200, _}, _, CSS}} = zev_tool_http:request(Client, get,
            {Base ++ "/static/built/tailwind.css", []}, []),
        BrowserEnv = [{"ZEV_TEST_BASE", Base},
            {"ZEV_STYLE_SCREENSHOTS", filename:join(Root, "_build/supabase-style-review")} | Env],
        ct:pal("~ts", [zev_tool_browser:run(Root, "supabase_style_test.ts", ["-A"],
            Release, BrowserEnv, 180000)]),
        ct:pal("Passed: ~s serves its account page and compiled CSS from a relocated release with generated source removed and no compiler/rebar3 on PATH.", [Name])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

availability(Root, App, Env) ->
    {ok, [Pin]} = file:consult(filename:join(Root, "apps/zev_cli/priv/supabase/runtime-pin.term")),
    Views = filename:join(Root, "docs/site/priv/views"),
    Partial = zev_tool_files:read(filename:join(Views, "supabase/availability.mustache")),
    Expected = case Pin of
        {ref, _} -> ~"These account features are awaiting release.";
        {tag, Tag} -> iolist_to_binary(["<code>", Tag, "</code>"])
    end,
    Expression = lists:flatten(io_lib:format(
        "Partial = ~p, Reader=fun(_,~p)->{ok,Partial};(_,_) -> {error,enoent} end, "
        "[begin {ok,S}=file:read_file(P), true=binary:match(S,~p)=/=nomatch, "
        "T=bbmustache:parse_binary(S,[raise_on_partial_miss,{partial_file_reader,Reader}]), "
        "H=bbmustache:compile(T,#{},[{key_type,binary}]), "
        "true=binary:match(H,~p)=/=nomatch end || P <- ~p], "
        "io:put_chars(\"availability_rendered\\n\"), halt().",
        [Partial, ~"supabase/availability", ~"{{> supabase/availability}}", Expected,
         [filename:join(Views, "docs/" ++ Name ++ ".mustache") || Name <- ["supabase", "supabase-existing"]]])),
    Output = run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, Env),
    true = binary:match(Output, ~"availability_rendered") =/= nomatch,
    case Pin of
        {ref, _} -> ok;
        {tag, _} -> [nomatch = binary:match(Partial, Word) ||
            Word <- [~"preview", ~"source", ~"commit", ~"awaiting release"]], ok
    end.

terms(Bytes) ->
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Bytes)), terms(Tokens, [], []).
terms([], [], Acc) -> lists:reverse(Acc);
terms([{dot, _} = Dot | Rest], Current, Acc) ->
    {ok, Term} = erl_parse:parse_term(lists:reverse([Dot | Current])),
    terms(Rest, [], [Term | Acc]);
terms([Token | Rest], Current, Acc) -> terms(Rest, [Token | Current], Acc).

renamed(Bytes, Name) ->
    Renamed = binary:replace(Bytes, ~"tasknotes", list_to_binary(Name), [global]),
    binary:replace(Renamed, list_to_binary("zev_" ++ Name ++ "_todos"), ~"zev_tasknotes_todos", [global]).

quick_command(Line, Cli, Name, Flags) ->
    ["zev" | Arguments] = string:lexemes(binary_to_list(binary:replace(Line, ~"tasknotes", list_to_binary(Name))), " "),
    [Cli | Arguments] ++ Flags.

configuration(App, Name, Env) ->
    Missing = setup_environment(Env),
    Expression = "try " ++ Name ++ "_config:load() of _ -> halt(1) catch error:Reason -> io:format(\"~tp~n\", [Reason]), halt() end.",
    Command = ["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression],
    Output = run(Command, App, Missing),
    true = binary:match(Output, ~"SUPABASE_PUBLISHABLE_KEY") =/= nomatch,
    Secret = "sb_secret_synthetic_never_print_me",
    Wrong = run(Command, App, lists:keystore("SUPABASE_PUBLISHABLE_KEY", 1, Missing,
        {"SUPABASE_PUBLISHABLE_KEY", Secret})),
    true = binary:match(Wrong, ~"wrong_key_type") =/= nomatch,
    nomatch = binary:match(Wrong, list_to_binary(Secret)),
    Publishable = "sb_publishable_synthetic_never_print_me",
    LocalWrong = run(Command, App, lists:keystore("AUTH_MODE", 1,
        lists:keystore("SUPABASE_SECRET_KEY", 1, Missing, {"SUPABASE_SECRET_KEY", Publishable}),
        {"AUTH_MODE", "local"})),
    true = binary:match(LocalWrong, ~"wrong_key_type") =/= nomatch,
    nomatch = binary:match(LocalWrong, list_to_binary(Publishable)),
    NoURL = run(Command, App, lists:keystore("SUPABASE_PUBLISHABLE_KEY", 1, Missing,
        {"SUPABASE_PUBLISHABLE_KEY", Publishable})),
    true = binary:match(NoURL, ~"SUPABASE_URL") =/= nomatch,
    nomatch = binary:match(NoURL, list_to_binary(Publishable)).

setup_environment(Env) ->
    lists:foldl(fun(Key, Acc) -> lists:keystore(Key, 1, Acc, {Key, false}) end, Env,
        ["SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEY", "SUPABASE_SECRET_KEY",
         "SUPABASE_TOKEN_KEY", "SUPABASE_TOKEN_KEY_FILE", "SUPABASE_ACCESS_TOKEN",
         "AUTH_MODE", "APP_ORIGIN", "SESSION_STORE", "SESSION_DATA_DIR", "LOCAL_ACCOUNT_DIR", "ZEV_TAILWIND_SKIP"]).

setup_journey(App, Name, Mode, Cli, Env) ->
    %% A synthetic hosted URL satisfies shape checks; none of these commands
    %% apply SQL or contact that provider. Configuration comes from this .env.
    URL = ~"https://aaaaaaaaaaaaaaaaaaaa.supabase.co",
    Key = case Mode of
        supabase -> ~"SUPABASE_PUBLISHABLE_KEY=sb_publishable_fixture_never_print";
        local -> ~"SUPABASE_SECRET_KEY=sb_secret_fixture_never_print"
    end,
    Base = ["SUPABASE_URL=", URL, "\n", Key, "\nAUTH_MODE=", atom_to_list(Mode),
        "\nAPP_ORIGIN=http://127.0.0.1:8080\nLOCAL_ACCOUNT_DIR=data/accounts\n"],
    EnvFile = filename:join(App, ".env"),
    ok = zev_tool_files:write(EnvFile, [Base, "SESSION_STORE=memory\n"]),
    ok = file:change_mode(EnvFile, 8#600),
    MemoryBytes = zev_tool_files:read(EnvFile),
    Plan = run([Cli, "supabase", "setup"], App, Env),
    true = binary:match(Plan, ~"aaaaaaaaaaaaaaaaaaaa") =/= nomatch,
    nomatch = binary:match(Plan, ~"fixture_never_print"),
    MemoryBytes = zev_tool_files:read(EnvFile),
    false = filelib:is_dir(filename:join(App, "data")),
    Durable = [Base, "SESSION_STORE=mnesia\nSESSION_DATA_DIR=data/development\n",
        case Mode of supabase -> "SUPABASE_TOKEN_KEY_FILE=secrets/supabase-token.key\n"; local -> [] end],
    ok = zev_tool_files:write(EnvFile, Durable),
    DurableBytes = zev_tool_files:read(EnvFile),
    SessionPlan = run([Cli, "supabase", "setup", "--sessions"], App, Env),
    true = binary:match(SessionPlan, ~"Local session setup") =/= nomatch,
    nomatch = binary:match(SessionPlan, ~"fixture_never_print"),
    false = filelib:is_dir(filename:join(App, "data")),
    false = filelib:is_dir(filename:join(App, "secrets")),
    DurableBytes = zev_tool_files:read(EnvFile),
    OfflineRequired = fail([Cli, "supabase", "setup", "--sessions", "--apply"], App, Env),
    true = binary:match(OfflineRequired, ~"--offline") =/= nomatch,
    false = filelib:is_dir(filename:join(App, "data")),
    false = filelib:is_dir(filename:join(App, "secrets")),
    Install = [Cli, "supabase", "setup", "--sessions", "--apply", "--offline"],
    Installed = run(Install, App, Env),
    true = binary:match(Installed, ~"storage installed") =/= nomatch,
    nomatch = binary:match(Installed, ~"fixture_never_print"),
    KeyBytes = key_fixture(App, Mode),
    case Mode of
        local -> create_account(App, Name, Env);
        supabase -> ok
    end,
    run(Install, App, Env),
    true = KeyBytes =:= key_fixture(App, Mode),
    DurableBytes = zev_tool_files:read(EnvFile),
    private_key_output(KeyBytes, storage_ready(App, Name, Mode, Env)),
    private_key_output(KeyBytes, missing_install_refused(App, Name, Env)),
    ok = file:delete(EnvFile).

create_account(App, Name, Env) ->
    File = filename:join(App, "data/accounts/accounts.sqlite3"),
    {ok, Info} = file:read_file_info(File),
    8#600 = Info#file_info.mode band 8#777,
    Expression = "Accounts = " ++ Name ++ "_accounts, " ++ """
        {ok, User} = Accounts:create(~"alice", ~"local test password"),
        {error, conflict} = Accounts:create(User, ~"another test password"),
        halt().
        """,
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, Env).

key_fixture(_, local) -> none;
key_fixture(App, supabase) ->
    Path = filename:join(App, "secrets/supabase-token.key"),
    Bytes = zev_tool_files:read(Path),
    32 = byte_size(base64:decode(Bytes)),
    {ok, Info} = file:read_file_info(Path),
    8#600 = Info#file_info.mode band 8#777,
    {ok, Parent} = file:read_file_info(filename:dirname(Path)),
    8#700 = Parent#file_info.mode band 8#777,
    Bytes.

private_key_output(none, _) -> ok;
private_key_output(Bytes, Output) ->
    nomatch = binary:match(Output, Bytes),
    nomatch = binary:match(Output, base64:decode(Bytes)), ok.

storage_ready(App, Name, Mode, Env) ->
    Tables = [Name ++ "_browser_sessions"] ++ case Mode of
        supabase -> [Name ++ "_supabase_auth"];
        local -> []
    end,
    Check = case Mode of
        supabase -> "";
        local ->
            "DB = " ++ Name ++ "_db, Accounts = " ++ Name ++ "_accounts, App = " ++ Name ++ ", " ++ """
                [#{start := {Module, Function, Args}}] = [C || #{id := Id} = C <- App:children(), Id =:= DB],
                {ok, Pool} = apply(Module, Function, Args),
                Ready = fun Wait(0) -> error(pool_timeout);
                    Wait(N) -> case zev_pool:status(DB) of
                        {ok, #{idle := 1}} -> ok;
                        _ -> timer:sleep(10), Wait(N - 1)
                    end
                end,
                ok = Ready(200),
                {ok, ~"alice"} = Accounts:verify(~"alice", ~"local test password"),
                error = Accounts:verify(~"alice", ~"another test password"),
                ok = gen_server:stop(Pool),
                """
    end,
    %% A new ordinary VM reopens the installed disk tables. It starts neither
    %% the application nor its HTTP listener, and never calls installation.
    Expression = lists:flatten(io_lib:format(
        "_ = ~s_config:load(), ok = mnesia:wait_for_tables(~p,10000), "
        "true = lists:all(fun(T)->mnesia:table_info(T,storage_type)=:=disc_copies end,~p), "
        "~sfalse = lists:keymember(~s,1,application:which_applications()), "
        "io:put_chars(\"durable_storage_reopened_without_http\\n\"), halt().",
        [Name, [list_to_atom(T) || T <- Tables], [list_to_atom(T) || T <- Tables], Check, Name])),
    Output = run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, Env),
    true = binary:match(Output, ~"durable_storage_reopened_without_http") =/= nomatch,
    nomatch = binary:match(Output, ~"fixture_never_print"), Output.

missing_install_refused(App, Name, Env) ->
    Empty = filename:join(App, "data/missing-session-install"),
    MissingEnv = lists:keystore("LOCAL_ACCOUNT_DIR", 1,
        lists:keystore("SESSION_DATA_DIR", 1, Env, {"SESSION_DATA_DIR", Empty}),
        {"LOCAL_ACCOUNT_DIR", Empty}),
    Expression = "process_flag(trap_exit,true), case application:ensure_all_started(" ++ Name ++
        ") of {error,_}-> undefined=whereis(" ++ Name ++ "_browser_sessions), "
        "io:put_chars(\"missing_session_install_refused\\n\"), halt(); _->halt(1) end.",
    Output = run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App, MissingEnv),
    true = binary:match(Output, ~"missing_session_install_refused") =/= nomatch,
    nomatch = binary:match(Output, ~"fixture_never_print"),
    [] = filelib:wildcard(filename:join(Empty, "*_browser_sessions.*")), Output.

snapshot(App) -> [{Path, zev_tool_files:read(Path)} || Path <-
    lists:sort(filelib:wildcard(filename:join(App, "**/*")) ++ filelib:wildcard(filename:join(App, ".*"))),
    filelib:is_regular(Path)].
fail(Command, Cwd, Env) ->
    {1, Output} = zev_tool_process:run(Command, #{cwd => Cwd, env => Env}, 300000), Output.
run(Command, Cwd, Env) -> zev_tool_distribution:run(Command, Cwd, Env, 300000).
