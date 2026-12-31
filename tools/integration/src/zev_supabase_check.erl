%% Verify Supabase guide modes in a designated disposable hosted project.
-module(zev_supabase_check).
-export([check/2, check/3]).

%% Fixture contains only the designated project credentials and confirmed test users.
%% Schema setup is an explicit operator step; this check never changes it.

check(Root, Fixture) ->
    check(Root, Fixture, [supabase, local]).

check(Root, Fixture, Modes) ->
    true = Modes =/= [],
    true = lists:all(fun(Mode) -> lists:member(Mode, [supabase, local]) end, Modes),
    [verify(Root, Fixture, Mode) || Mode <- Modes], ok.

verify(Root, Fixture, Mode) -> zev_tool_files:temporary(fun(Work) ->
    Local = zev_tool_release:environment(zev_tool_guide:fixture(Root, Work, "Supabase URL Key Check")),
    Users = maps:get(~"users", Fixture),
    Alice = maps:get(~"alice", Users), Bob = maps:get(~"bob", Users),
    Username = fun(User, Name) -> case Mode of
        supabase -> binary_to_list(maps:get(~"email", User));
        local -> Name
    end end,
    ServerSecret = case maps:find(~"secret_key", Fixture) of
        {ok, Secret} -> [{"ZEV_TEST_SECRET", binary_to_list(Secret)}];
        error -> []
    end,
    Env = [{"PATH", zev_tool_registry:source(Root, Local, "bin") ++ ":" ++ os:getenv("PATH")},
        {"ZEV_AUTH_ALICE_USERNAME", Username(Alice, local_name(~"alice", Alice))},
        {"ZEV_AUTH_ALICE_ID", binary_to_list(maps:get(~"id", Alice))},
        {"ZEV_AUTH_BOB_USERNAME", Username(Bob, local_name(~"bob", Bob))},
        {"ZEV_AUTH_ALICE_PASSWORD", binary_to_list(maps:get(~"password", Alice))},
        {"ZEV_AUTH_BOB_PASSWORD", binary_to_list(maps:get(~"password", Bob))} |
        ServerSecret ++ Local],
    Version = zev_supabase_setup_check:runtime_version(Root),
    Flags = case Mode of supabase -> []; local -> ["--local-auth"] end,
    run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", "tasknotes", "--supabase" | Flags], Work, Env),
    App = filename:join(Work, "tasknotes"), Cli = filename:join(App, "bin/zev"),
    Runtime = runtime(Fixture, Mode, Work),
    Durable = Mode =:= supabase,
    try
    %% Exercise the documented .env fallback during development, then host
    %% environment overrides with no .env in the relocated release.
    ok = zev_tool_files:write(filename:join(App, ".env"),
        [[Name, "=", Value, "\n"] || {Name, Value} <- Runtime]),
    ok = file:change_mode(filename:join(App, ".env"), 8#600),
    case Durable of
        true -> run([Cli, "supabase", "setup", "--sessions", "--apply", "--offline"], App, Env);
        false -> ok
    end,
    api_example(Root, App, Mode),
    run(["rebar3", "clean"], App, Env), run(["rebar3", "as", "test", "clean"], App, Env),
    run([Cli, "build"], App, Env), run([Cli, "test"], App, Env),
    Packages = zev_tool_distribution:packages(),
    Names = case Mode of supabase -> ["zev", "zev_cli", "zev_dev", "zev_supabase", "zev_supabase_web", "zev_env", "zev_session", "zev_session_mnesia", "zev_csrf"];
        local -> ["zev", "zev_cli", "zev_dev", "zev_supabase", "zev_supabase_web", "zev_env", "zev_session", "zev_session_mnesia", "zev_csrf", "zev_sqlite"] end,
    ok = zev_tool_distribution:closure(App, lists:usort(["tasknotes" |
        lists:append([maps:get(Name, Packages) || Name <- Names])])),
    zev_tool_distribution:locked(App, Version),
    case Mode of local -> setup(Root, App, Env); supabase -> ok end,
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    Port = zev_tool_http:free_port(), Base = base(Port),
    DevelopmentEnv = [{"APP_ORIGIN", Base}, {"PORT", integer_to_list(Port)} | Env],
    Start = fun() -> zev_tool_process:start([Cli, "server", "--port", integer_to_list(Port), "--no-reload"],
        #{cwd => App, env => DevelopmentEnv, pty => true}) end,
    State = filename:join(Work, "development browser state"),
    journeys(Root, App, DevelopmentEnv, Base, State, Start, fun zev_tool_process:quit/1,
        Durable, interactive_refresh()),
    release(Root, Work, App, Runtime ++ Env, State, Durable),
    unavailable(Root, App, Runtime ++ Env, Mode),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    io:format("Passed: Supabase ~p sign-in, private browser CRUD, revisions, logout, restart and relocated release.~n", [Mode])
    after cleanup(Root, App, Fixture, Mode, Env) end
end).

local_name(Name, #{~"id" := <<Prefix:8/binary, _/binary>>}) ->
    binary_to_list(<<"zev157", Name/binary, Prefix/binary>>).

api_example(Root, App, supabase) ->
    ok = zev_tool_guide:copy_samples(Root, App, [{"supabase_api", "src/tasknotes_api.erl"}]),
    zev_tool_files:replace(filename:join(App, "src/tasknotes.erl"),
        ~"].\n\nconfig()", ~"] ++ tasknotes_api:routes().\n\nconfig()");
api_example(_, _, local) -> ok.

cleanup(_Root, App, Fixture, Mode, Env) ->
    Beams = filelib:wildcard(filename:join(App, "_build/default/lib/**/ebin/zev_supabase.beam")),
    case Beams of
        [] -> ok;
        [_] -> cleanup_records(App, Fixture, Mode, Env)
    end.

cleanup_records(App, Fixture, supabase, Env) ->
    CleanupEnv = [{"SUPABASE_URL", binary_to_list(maps:get(~"url", Fixture))},
        {"SUPABASE_PUBLISHABLE_KEY", binary_to_list(maps:get(~"publishable_key", Fixture))} | Env],
    Expression = "Client = zev_supabase:new(#{url => list_to_binary(os:getenv(\"SUPABASE_URL\")), "
        "key => list_to_binary(os:getenv(\"SUPABASE_PUBLISHABLE_KEY\"))}), "
        "{ok, Tokens} = zev_supabase_auth:sign_in(Client, unicode:characters_to_binary(os:getenv(\"ZEV_FIXTURE_EMAIL\")), "
        "unicode:characters_to_binary(os:getenv(\"ZEV_FIXTURE_PASSWORD\"))), "
        "Access = maps:get(<<\"access_token\">>, Tokens), "
        "Owner = list_to_binary(os:getenv(\"ZEV_FIXTURE_OWNER\")), "
        "{ok, Status, _} = zev_supabase:request(Client, delete, <<\"/rest/v1/zev_tasknotes_todos\">>, "
        "[{<<\"owner_id\">>, <<\"eq.\", Owner/binary>>}], {user, Access}, undefined), "
        "true = Status >= 200 andalso Status < 300, "
        "_ = zev_supabase_auth:sign_out(Client, Access), halt().",
    Users = maps:get(~"users", Fixture),
    [run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression], App,
        [{"ZEV_FIXTURE_EMAIL", binary_to_list(maps:get(~"email", User))},
         {"ZEV_FIXTURE_PASSWORD", binary_to_list(maps:get(~"password", User))},
         {"ZEV_FIXTURE_OWNER", binary_to_list(maps:get(~"id", User))} | CleanupEnv]) ||
        Name <- [~"alice", ~"bob"], User <- [maps:get(Name, Users)]],
    io:put_chars("Cleaned records through the disposable verification identities.\n");
cleanup_records(App, Fixture, local, Env) ->
    CleanupEnv = [{"SUPABASE_URL", binary_to_list(maps:get(~"url", Fixture))},
        {"SUPABASE_SECRET_KEY", binary_to_list(maps:get(~"secret_key", Fixture))} | Env],
    Users = maps:get(~"users", Fixture),
    Owners = ["local:" ++ local_name(Name, maps:get(Name, Users)) || Name <- [~"alice", ~"bob"]],
    %% Only the two fixture-owned identities are cleaned. Other records and SQL
    %% schema are untouched, including the prior SQL sentinel.
    Expression = "Client = zev_supabase:new(#{url => list_to_binary(os:getenv(\"SUPABASE_URL\")), "
        "key => list_to_binary(os:getenv(\"SUPABASE_SECRET_KEY\"))}), "
        "Owner = list_to_binary(os:getenv(\"ZEV_FIXTURE_OWNER\")), "
        "{ok, 200, _} = zev_supabase:request(Client, delete, <<\"/rest/v1/zev_tasknotes_todos\">>, "
        "[{<<\"owner_id\">>, <<\"eq.\", Owner/binary>>}], server, undefined), halt().",
    [run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Expression],
        App, [{"ZEV_FIXTURE_OWNER", Owner} | CleanupEnv]) || Owner <- Owners],
    io:put_chars("Cleaned records owned by the disposable verification identities.\n").


runtime(Fixture, Mode, Work) ->
    Base = [{"SUPABASE_URL", binary_to_list(maps:get(~"url", Fixture))},
     {"AUTH_MODE", atom_to_list(Mode)},
     {"LOCAL_ACCOUNT_DIR", filename:join(Work, "local accounts")}],
    case Mode of
        supabase ->
            Secrets = filename:join(Work, "provider secrets"),
            ok = file:make_dir(Secrets),
            ok = file:change_mode(Secrets, 8#700),
            [{"SUPABASE_PUBLISHABLE_KEY", binary_to_list(maps:get(~"publishable_key", Fixture))},
            {"SESSION_STORE", "mnesia"},
            {"SESSION_DATA_DIR", filename:join(Work, "durable provider sessions")},
            {"SUPABASE_TOKEN_KEY_FILE", filename:join(Secrets, "durable provider key")} | Base];
        local -> [{"SUPABASE_SECRET_KEY", binary_to_list(maps:get(~"secret_key", Fixture))} | Base]
    end.

setup(Root, App, Env) ->
    Command = string:lexemes(binary_to_list(string:trim(sample(Root, "supabase_local_operator_shell"))), " "),
    Shell = zev_tool_process:start(Command, #{cwd => App, env => Env, pty => true}),
    try
        zev_tool_process:output(Shell, ~"Eshell", 90000),
        accounts(Root, Shell, Env),
        zev_tool_process:quit(Shell), no_credentials(Shell, Env, [])
    after zev_tool_process:stop(Shell) end.

accounts(Root, Shell, Env) ->
    Code = zev_tool_guide:expression(Root, "supabase_local_setup"),
    Aliased = binary:replace(binary:replace(Code, ~"alice",
        list_to_binary(proplists:get_value("ZEV_AUTH_ALICE_USERNAME", Env)), [global]),
        ~"bob", list_to_binary(proplists:get_value("ZEV_AUTH_BOB_USERNAME", Env)), [global]),
    ok = zev_tool_process:send(Shell, <<Aliased/binary, ", io:format(\"~nPG_ACCOUNTS_READY~n\").\n">>),
    [begin
        zev_tool_process:output(Shell, ["Password for ", User, ": "], 90000),
        ok = zev_tool_process:send(Shell, iolist_to_binary([proplists:get_value(Key, Env), "\n"]))
    end || {User, Key} <- [{proplists:get_value("ZEV_AUTH_ALICE_USERNAME", Env), "ZEV_AUTH_ALICE_PASSWORD"},
        {proplists:get_value("ZEV_AUTH_BOB_USERNAME", Env), "ZEV_AUTH_BOB_PASSWORD"}]],
    zev_tool_process:output(Shell, ~B"[\r\n]PG_ACCOUNTS_READY\r?\n", 90000),
    ok.

journeys(Root, App, Env, Base, State, Start, Stop, Durable, Refresh) ->
    Modes = case Durable of
        true -> ["journey", "refresh", "restart", "revoked"];
        false -> ["journey", "restart"]
    end,
    [visit(Root, App, Env, Base, State, Mode, Start, Stop, Durable, Refresh) || Mode <- Modes], ok.
visit(Root, App, Env, Base, State, Mode, Start, Stop, Durable, Refresh) ->
    Server = Start(), Client = zev_tool_http:open(zev_supabase_probe),
    try
        zev_tool_guide:serving(Server, Client, Base, "/login", ~"Sign in"),
        case {Mode, Refresh} of {"refresh", {Force, _}} -> Force(Server); _ -> ok end,
        io:format("~ts", [zev_tool_browser:run(Root, "auth_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", Base}, {"ZEV_AUTH_MODE", Mode}, {"ZEV_AUTH_STATE", State},
             {"ZEV_AUTH_DURABLE", case Durable of true -> "1"; false -> "0" end},
             {"ZEV_AUTH_LABEL", "Email or username"}, {"ZEV_AUTH_SEARCH", "false"} | Env], 180000)]),
        case {Mode, Refresh} of {"refresh", {_, Prove}} -> Prove(Server); _ -> ok end,
        Tokens = case {Mode, filelib:is_regular(filename:join(App, "src/tasknotes_api.erl"))} of
            {"journey", true} -> [bearer_api(App, Env, Base, State)];
            _ -> []
        end,
        case Durable andalso Mode =:= "restart" of
            true ->
                ok = zev_tool_process:signal(Server, 9),
                #{status := {signal, sigkill, _}} = zev_tool_process:until(Server,
                    fun(#{status := Status}) -> Status =/= running end, 10000);
            false -> Stop(Server)
        end,
        no_credentials(Server, Env, filelib:wildcard(filename:join(State, "*.json"))),
        #{output := Output} = zev_tool_process:snapshot(Server),
        [true = binary:match(Output, Token) =:= nomatch || Token <- Tokens]
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

%% Test tooling forces only the authority's in-memory expiry. The next ordinary
%% browser request must use the real hosted refresh endpoint and durably replace
%% every refresh token; no production test API or token is exposed.
force_refresh_code() ->
    "ZevState0 = sys:get_state(tasknotes_supabase_auth), "
        "ZevRows0 = maps:get(rows, ZevState0), "
        "ZevOldRefreshHashes = lists:sort([crypto:hash(sha256, maps:get(<<\"refresh_token\">>, maps:get(tokens, R))) "
        "|| R <- maps:values(ZevRows0), maps:get(status, R) =:= ready]), "
        "true = ZevOldRefreshHashes =/= [], "
        "persistent_term:put({zev_supabase_check, old_refresh_hashes}, ZevOldRefreshHashes), "
        "ZevRows1 = maps:map(fun(_, #{status := ready, tokens := T} = R) -> "
        "R#{tokens => T#{<<\"expires_at\">> => erlang:system_time(second)}}; (_, R) -> R end, ZevRows0), "
        "_ = sys:replace_state(tasknotes_supabase_auth, fun(S) -> S#{rows => ZevRows1} end), "
        "hosted_refresh_ready".

prove_refresh_code() ->
    "ZevState1 = sys:get_state(tasknotes_supabase_auth), "
        "ZevRows2 = maps:get(rows, ZevState1), "
        "ZevNewRefreshHashes = lists:sort([crypto:hash(sha256, maps:get(<<\"refresh_token\">>, maps:get(tokens, R))) "
        "|| R <- maps:values(ZevRows2), maps:get(status, R) =:= ready]), "
        "ZevOldRefreshHashes = persistent_term:get({zev_supabase_check, old_refresh_hashes}), "
        "true = length(ZevOldRefreshHashes) =:= length(ZevNewRefreshHashes), "
        "true = lists:all(fun(H) -> not lists:member(H, ZevNewRefreshHashes) end, ZevOldRefreshHashes), "
        "true = persistent_term:erase({zev_supabase_check, old_refresh_hashes}), "
        "hosted_refresh_rotated".

interactive_refresh() ->
    {fun(Server) ->
        Code = force_refresh_code() ++ ", io:format(\"~nHOSTED_REFRESH_READY~n\").\n",
        ok = zev_tool_process:send(Server, list_to_binary(Code)),
        zev_tool_process:output(Server, ~B"[\r\n]HOSTED_REFRESH_READY\r?\n", 30000), ok
    end, fun(Server) ->
        Code = prove_refresh_code() ++ ", io:format(\"~nHOSTED_REFRESH_ROTATED~n\").\n",
        ok = zev_tool_process:send(Server, list_to_binary(Code)),
        zev_tool_process:output(Server, ~B"[\r\n]HOSTED_REFRESH_ROTATED\r?\n", 30000),
        io:put_chars("Passed: hosted Supabase refresh rotated every durable provider credential.\n")
    end}.

bearer_api(App, Env, Base, State) ->
    [SavedPath | _] = lists:sort(filelib:wildcard(filename:join(State, "*.json"))),
    #{~"alice" := #{~"cookie" := Cookie, ~"title" := Own},
      ~"bob" := #{~"cookie" := OtherCookie, ~"title" := Foreign}} = json:decode(zev_tool_files:read(SavedPath)),
    TokenFile = filename:join(State, "private bearer token"),
    ok = zev_tool_files:write(TokenFile, <<>>),
    ok = file:change_mode(TokenFile, 8#600),
    AuthEnv = [{"ZEV_BEARER_TOKEN_FILE", TokenFile} | Env],
    %% The separate runtime uses the generated app's pinned Auth implementation.
    %% Tokens travel through a private file, never stdout or the command line.
    ClientExpression = "Local = zev_env:from_file(\".env\"), "
        "Client = zev_supabase:new(#{url => zev_env:required(\"SUPABASE_URL\", Local), "
        "key => zev_env:reveal(zev_env:secret(\"SUPABASE_PUBLISHABLE_KEY\", Local))}), ",
    Login = ClientExpression ++ "{ok, Tokens} = zev_supabase_auth:sign_in(Client, "
        "unicode:characters_to_binary(os:getenv(\"ZEV_AUTH_ALICE_USERNAME\")), "
        "unicode:characters_to_binary(os:getenv(\"ZEV_AUTH_ALICE_PASSWORD\"))), "
        "Access = maps:get(<<\"access_token\">>, Tokens), "
        "ok = file:write_file(os:getenv(\"ZEV_BEARER_TOKEN_FILE\"), Access)",
    Logout = ClientExpression ++ "{ok, Access} = file:read_file(os:getenv(\"ZEV_BEARER_TOKEN_FILE\")), "
        "_ = zev_supabase_auth:sign_out(Client, Access)",
    Client = zev_tool_http:open(zev_supabase_bearer),
    %% Send exactly the saved fixture cookie chosen for each assertion.
    ok = httpc:set_options([{cookies, disabled}], Client),
    try
        AuthOutput = private_auth(App, AuthEnv, Login),
        Token = zev_tool_files:read(TokenFile),
        true = byte_size(Token) > 0,
        true = binary:match(AuthOutput, Token) =:= nomatch,
        Headers = [{"cookie", binary_to_list(Cookie)}],
        %% Confirm the supplied cookie still authenticates this browser session.
        {ok, {{_, 200, _}, _, _}} = zev_tool_http:request(Client, get,
            {Base ++ "/todos", Headers}, [{timeout, 12000}]),
        [begin
            {Status, _, _} = api_request(Client, Base, Authorization ++ Headers, Token),
            401 = Status
        end || Authorization <- [[], [{"authorization", "Bearer"}],
            [{"authorization", "Basic invalid"}], [{"authorization", "Bearer invalid.jwt.token"}]]],
        %% The bearer identity wins even when the other user's cookie is sent.
        {200, _, Body} = api_request(Client, Base,
            [{"authorization", "Bearer " ++ binary_to_list(Token)},
             {"cookie", binary_to_list(OtherCookie)}], Token),
        #{~"data" := Rows} = json:decode(Body),
        UserId = list_to_binary(proplists:get_value("ZEV_AUTH_ALICE_ID", Env)),
        true = Rows =/= [],
        true = lists:all(fun(#{~"attributes" := Attributes}) ->
            maps:get(~"owner_id", Attributes) =:= UserId
        end, Rows),
        true = binary:match(Body, Own) =/= nomatch,
        true = binary:match(Body, Foreign) =:= nomatch,
        io:put_chars("Passed: canonical bearer API rejects cookie fallback and returns verified user-owned data without credentials.\n"),
        Token
    after
        try
            Output = private_auth(App, AuthEnv, Logout),
            Access = zev_tool_files:read(TokenFile),
            case Access of <<>> -> ok; _ -> true = binary:match(Output, Access) =:= nomatch end
        after ok = file:delete(TokenFile), zev_tool_http:close(Client) end
    end.

private_auth(App, Env, Expression) ->
    Safe = "try " ++ Expression ++ ", halt() catch _:_ -> halt(1) end.",
    {Status, Output} = zev_tool_process:run(["erl", "-noshell", "-pa" |
        zev_tool_guide:paths(App)] ++ ["-eval", Safe], #{cwd => App, env => Env}, 30000),
    %% Avoid including provider responses or token-bearing terms in failures.
    0 = Status, Output.

api_request(Client, Base, Headers, Token) ->
    case zev_tool_http:request(Client, get, {Base ++ "/api/todos", Headers}, [{timeout, 12000}]) of
        {ok, {{_, Status, _}, ResponseHeaders, Body}} ->
            true = binary:match(Body, Token) =:= nomatch,
            true = binary:match(term_to_binary(ResponseHeaders), Token) =:= nomatch,
            "no-store" = proplists:get_value("cache-control", ResponseHeaders),
            {Status, ResponseHeaders, Body};
        _ -> error(bearer_request_failed)
    end.

no_credentials(Process, Env, Paths) ->
    #{output := Output} = zev_tool_process:snapshot(Process),
    Cookies = lists:append([[maps:get(~"cookie", Record) || Record <- maps:values(json:decode(
        zev_tool_files:read(Path)))] || Path <- Paths]),
    Values = [begin [_, Value] = binary:split(string:trim(Pair), ~"="), Value end ||
        Cookie <- Cookies, Pair <- binary:split(Cookie, ~";", [global])],
    Secrets = [list_to_binary(Value) || Key <-
        ["ZEV_AUTH_ALICE_PASSWORD", "ZEV_AUTH_BOB_PASSWORD", "SUPABASE_SECRET_KEY", "ZEV_TEST_SECRET"],
        Value <- [proplists:get_value(Key, Env)], Value =/= undefined],
    [nomatch = binary:match(Output, Secret) || Secret <- [~"tasknotes-pbkdf2-sha256$" | Secrets ++ Values]], ok.

release(Root, Work, App, Env, DevelopmentState, Durable) ->
    Node = "tasknotes_supabase_" ++ os:getpid(),
    ok = zev_tool_files:replace(filename:join(App, "config/vm.args"), ~"tasknotes@localhost", Node ++ "@localhost"),
    run([filename:join(App, "bin/zev"), "release"], App, Env),
    Release = filename:join(Work, "relocated private notes release"), Hidden = App ++ " hidden",
    ok = zev_tool_files:copy(filename:join(App, "_build/prod/rel/tasknotes"), Release, fun(_) -> false end),
    ok = file:rename(App, Hidden),
    try
        Port = zev_tool_http:free_port(), Base = base(Port),
        Mode = proplists:get_value("AUTH_MODE", Env),
        Runtime = case Mode of
            "local" -> [{"LOCAL_ACCOUNT_DIR", filename:join(Work, "release accounts")} |
                proplists:delete("LOCAL_ACCOUNT_DIR", Env)];
            "supabase" -> [{"SESSION_DATA_DIR", filename:join(Work, "release provider sessions")} |
                proplists:delete("SESSION_DATA_DIR", Env)]
        end,
        ReleaseEnv = [{"APP_ORIGIN", Base}, {"PORT", integer_to_list(Port)} | Runtime],
        Launcher = filename:join(Release, "bin/tasknotes"),
        case Mode of
            "local" -> release_accounts(Root, Launcher, Release, ReleaseEnv, Node);
            "supabase" -> release_sessions(Root, Launcher, Release, ReleaseEnv, Node)
        end,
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
        %% A fresh release store cannot accept development cookies, but remote
        %% records and revisions still survive packaging. Retire the temporary
        %% sessions created for that proof before measuring refresh rotation.
        CrossEnv = [{"ZEV_AUTH_LOGOUT_AFTER_RESTART", "1"} | ReleaseEnv],
        visit(Root, Release, CrossEnv, Base, DevelopmentState, "restart", Start, Stop, false, none),
        [] = filelib:wildcard(filename:join(Release, "**/.env")),
        ReleaseRefresh = {fun(_) ->
                hosted_refresh_ready = zev_tool_release:call(
                    [Launcher, "eval", force_refresh_code() ++ "."], Release, ReleaseEnv)
            end,
            fun(_) ->
                hosted_refresh_rotated = zev_tool_release:call(
                    [Launcher, "eval", prove_refresh_code() ++ "."], Release, ReleaseEnv),
                io:put_chars("Passed: hosted Supabase release refresh rotated every durable provider credential.\n")
            end},
        journeys(Root, Release, ReleaseEnv, Base, filename:join(Work, "release browser state"),
            Start, Stop, Durable, ReleaseRefresh)
    after ok = file:rename(Hidden, App) end.

unavailable(_Root, App, Env, Mode) ->
    Port = zev_tool_http:free_port(), Base = base(Port),
    MissingPort = zev_tool_http:free_port(),
    BadURL = "https://127.0.0.1:" ++ integer_to_list(MissingPort),
    MemoryEnv = proplists:delete("SESSION_STORE", proplists:delete("SUPABASE_URL", Env)),
    Runtime = [{"SUPABASE_URL", BadURL}, {"SESSION_STORE", "memory"}, {"APP_ORIGIN", Base},
        {"PORT", integer_to_list(Port)} | MemoryEnv],
    Server = zev_tool_process:start([filename:join(App, "bin/zev"), "server", "--port",
        integer_to_list(Port), "--no-reload"], #{cwd => App, env => Runtime, pty => true}),
    Client = zev_tool_http:open(zev_supabase_unavailable),
    try
        zev_tool_guide:serving(Server, Client, Base, "/login", ~"Sign in"),
        {ok, {{_, 200, _}, _, _}} = zev_tool_http:request(Client, get, {Base ++ "/", []}, []),
        Token = csrf(zev_tool_http:get(Client, Base ++ "/login")),
        Login = zev_tool_http:post_form(Client, Base ++ "/login",
            [{~"csrf", Token}, {~"username", list_to_binary(proplists:get_value("ZEV_AUTH_ALICE_USERNAME", Env))},
             {~"password", list_to_binary(proplists:get_value("ZEV_AUTH_ALICE_PASSWORD", Env))}],
             [{"origin", Base}], [{timeout, 12000}]),
        case Mode of
            supabase -> {ok, {{_, 503, _}, _, _}} = Login;
            local ->
                {ok, {{_, 303, _}, _, _}} = Login,
                {ok, {{_, 503, _}, _, _}} = zev_tool_http:request(Client, get,
                    {Base ++ "/todos", []}, [{timeout, 12000}]),
                Form = csrf(zev_tool_http:get(Client, Base ++ "/todos/new")),
                {ok, {{_, 503, _}, _, _}} = zev_tool_http:post_form(Client, Base ++ "/todos",
                    [{~"csrf", Form}, {~"title", ~"Unavailable write"}, {~"completed", ~"false"}],
                    [{"origin", Base}], [{timeout, 12000}])
        end,
        zev_tool_process:quit(Server), no_credentials(Server, Env, []),
        io:format("Passed: ~p unavailable-service responses are bounded; public home remains available.~n", [Mode])
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

csrf(Body) ->
    {match, [Token]} = re:run(Body, ~B|name="csrf" value="([^"]+)"|, [{capture, [1], binary}]), Token.

release_accounts(Root, Launcher, Release, Env, Node) ->
    Command = string:lexemes(binary_to_list(string:trim(sample(Root,
        "supabase_local_release_operator"))), " "),
    Shell = zev_tool_process:start(Command, #{cwd => Release, env => Env, pty => true}),
    try
        zev_tool_process:output(Shell, ~"Eshell", 90000),
        zev_tool_release:identity(Launcher, Release, Env, Shell, Node),
        Bootstrap = zev_tool_guide:expression(Root, "supabase_local_release_bootstrap"),
        ok = zev_tool_process:send(Shell, <<Bootstrap/binary, ", io:format(\"~nSUPABASE_LOCAL_LIBRARIES~n\").\n">>),
        zev_tool_process:output(Shell, ~B"[\r\n]SUPABASE_LOCAL_LIBRARIES\r?\n", 30000),
        accounts(Root, Shell, Env),
        zev_tool_process:quit(Shell), no_credentials(Shell, Env, [])
    after zev_tool_process:stop(Shell) end.

release_sessions(Root, Launcher, Release, Env, Node) ->
    Command = string:lexemes(binary_to_list(string:trim(sample(Root,
        "supabase_local_release_operator"))), " "),
    Shell = zev_tool_process:start(Command, #{cwd => Release, env => Env, pty => true}),
    try
        zev_tool_process:output(Shell, ~"Eshell", 90000),
        zev_tool_release:identity(Launcher, Release, Env, Shell, Node),
        Setup = zev_tool_guide:expression(Root, "supabase_session_release_setup"),
        ok = zev_tool_process:send(Shell, <<Setup/binary,
            ", io:format(\"~nSUPABASE_RELEASE_SESSIONS_READY~n\").\n">>),
        zev_tool_process:output(Shell, ~B"[\r\n]SUPABASE_RELEASE_SESSIONS_READY\r?\n", 30000),
        zev_tool_process:quit(Shell), no_credentials(Shell, Env, [])
    after zev_tool_process:stop(Shell) end.

relocated(Command) ->
    binary:replace(Command, ~"_build/prod/rel/tasknotes/bin/tasknotes", ~"bin/tasknotes").

sample(Root, Name) -> zev_tool_guide:sample(Root, Name).
base(Port) -> "http://127.0.0.1:" ++ integer_to_list(Port).
run(Command, Cwd, Env) -> zev_tool_distribution:run(Command, Cwd, Env, 300000).
