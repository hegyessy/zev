%% Setup authority is supplied to an operator's Supabase CLI, never the app.
-module(zev_cli_supabase_setup).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([run/2, run_sessions/3]).
-ifdef(TEST).
-export([plan/3, execute/3, command_result/1, sessions_plan/2, sessions_execute/3]).
-endif.

run(Root, Options) ->
    Local = environment_file(Root),
    Environment = maps:from_list([{Name, unicode:characters_to_list(zev_env:get(Name, Default, Local))} ||
        {Name, Default} <- [{"SUPABASE_URL", <<>>},
            {"APP_ORIGIN", ~"http://127.0.0.1:8080"}, {"AUTH_MODE", ~"supabase"}]]),
    Plan = plan(Root, Options, Environment),
    runtime_key(maps:get(auth_mode, Plan), Local),
    print_plan(Plan),
    case maps:get(apply, Options, false) of
        false -> 0;
        true -> execute(Plan, Options, fun command/3)
    end.

runtime_key(Mode, Local) ->
    {Name, Prefix} = case Mode of
        supabase -> {"SUPABASE_PUBLISHABLE_KEY", ~"sb_publishable_"};
        local -> {"SUPABASE_SECRET_KEY", ~"sb_secret_"}
    end,
    Key = zev_env:get(Name, <<>>, Local),
    case binary:match(Key, Prefix) of
        {0, Size} when byte_size(Key) > Size ->
            io:format("Runtime key: expected ~s type present; provider acceptance is checked when the app connects.\n", [Name]);
        _ -> fail(["Configure ", Name, " with the expected modern key type. Setup never prints or uses this key for DDL."])
    end.

plan(Root, Options, Environment) ->
    URL = maps:get("SUPABASE_URL", Environment, ""),
    Ref = project_ref(URL),
    case maps:get(project_ref, Options, Ref) of
        Ref -> ok;
        _ -> fail("The project reference does not match SUPABASE_URL. Nothing applied.")
    end,
    Origin = origin(maps:get("APP_ORIGIN", Environment, "http://127.0.0.1:8080")),
    Mode = case maps:get("AUTH_MODE", Environment, "supabase") of
        "supabase" -> supabase;
        "local" -> local;
        _ -> fail("AUTH_MODE must be supabase or local. Nothing applied.")
    end,
    Schema = filename:join(Root, "priv/migrations/001_private_todos.sql"),
    case file:read_file(Schema) of
        {ok, SQL} -> #{root => Root, schema => Schema, sql => SQL,
            project_ref => Ref, origin => Origin, auth_mode => Mode};
        _ -> fail("Run setup from a generated Supabase app with priv/migrations/001_private_todos.sql.")
    end.

project_ref(URL) ->
    %% Exact hosted URL only: never send setup authority to a supplied endpoint.
    case re:run(URL, ~S"^https://([a-z0-9]{20})\.supabase\.co/?\z",
            [{capture, [1], list}]) of
        {match, [Ref]} -> Ref;
        _ -> fail("Set SUPABASE_URL to https://PROJECT_REF.supabase.co in .env or the host environment. Custom domains and local providers need their own SQL workflow.")
    end.

origin(Value) ->
    try
        true = byte_size(unicode:characters_to_binary(Value)) =< 2048,
        #{scheme := Scheme, host := Host} = URI = uri_string:parse(Value),
        Local = lists:member(Host, ["127.0.0.1", "localhost", "::1"]),
        true = Scheme =:= "https" orelse (Scheme =:= "http" andalso Local),
        true = length(Host) > 0 andalso length(Host) =< 253,
        true = re:run(Host, ~S/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/,
            [{capture, none}]) =:= match orelse
            element(1, inet:parse_ipv6_address(Host)) =:= ok,
        Port = maps:get(port, URI, 443),
        true = is_integer(Port) andalso Port > 0 andalso Port =< 65535,
        false = maps:is_key(userinfo, URI),
        false = maps:is_key(query, URI),
        false = maps:is_key(fragment, URI),
        "" = maps:get(path, URI, ""),
        Value
    catch _:_ -> fail("APP_ORIGIN must be an HTTPS origin, or an HTTP localhost origin, without credentials, path, query or fragment.") end.

print_plan(#{schema := Schema, project_ref := Ref, origin := Origin, auth_mode := Mode}) ->
    io:format("Supabase setup target: ~s~nSchema: ~ts~n", [Ref, Schema]),
    io:put_chars("Database plan: create the private zev_tasknotes_todos table, title constraints, owner index, revision trigger, explicit table grants and four owner policies; enable row-level security.\n"
        "A matching installed schema is preserved. An incompatible existing schema stops setup; no existing records are replaced.\n"
        "Application plan: no configuration, email templates, accounts or runtime files are changed.\n"
        "Schema and policy readiness is established by the guarded SQL when --apply runs; this plan does not contact the provider.\n"),
    case Mode of
        supabase ->
            io:format("Auth settings: enable Email/password and public signup; require email confirmation. Set Site URL to ~ts and allow the exact callback URL ~ts/auth/callback.\n", [Origin, Origin]),
            io:put_chars("Keep provider-default PKCE confirmation/recovery links. Configure custom SMTP before inviting ordinary users; default SMTP is restricted. New Free projects need custom SMTP to edit email templates.\n"
                "Create your account through /register, confirm the email, then sign in. Recover passwords through /forgot-password. Setup sends no emails and creates no accounts.\n");
        local -> io:put_chars("Local accounts: Supabase Auth settings do not apply. Follow docs/supabase.md for the application-owned account setup and recovery procedure.\n")
    end,
    io:format("To apply deliberately: bin/zev supabase setup --apply --project-ref ~s\n", [Ref]),
    io:put_chars("Install the Supabase CLI, then run supabase login or provide SUPABASE_ACCESS_TOKEN only to this setup process. Never store setup authority in the app's .env or use a runtime secret key for DDL.\n").

execute(Plan, Options, Run) ->
    case {maps:get(apply, Options, false), maps:get(dry_run, Options, false)} of
        {false, _} -> 0;
        {true, true} -> fail("--apply and --dry-run cannot be combined.");
        {true, false} ->
            Ref = maps:get(project_ref, Plan),
            case maps:get(project_ref, Options, undefined) of
                Ref -> ok;
                _ -> fail("--apply requires the matching --project-ref REF. Nothing applied.")
            end,
            case binary:match(maps:get(sql, Plan), ~"-- zev setup: guarded private todos v1") of
                nomatch -> fail("This schema lacks the repeat and drift guard. Update the generated setup SQL before using --apply; manual SQL remains available.");
                _ -> ok
            end,
            Tool = "supabase",
            Root = maps:get(root, Plan),
            case Run(Tool, ["db", "query", "--help"], Root) of
                {0, Help} ->
                    true_or_fail(binary:match(Help, ~"--project-ref") =/= nomatch andalso
                        binary:match(Help, ~"--file") =/= nomatch,
                        "Upgrade the Supabase CLI: db query must support --project-ref and --file. Nothing applied.");
                _ -> fail("Cannot inspect the Supabase CLI. Check its installation separately. Nothing applied.")
            end,
            true_or_fail(file:read_file(maps:get(schema, Plan)) =:= {ok, maps:get(sql, Plan)},
                "The schema file changed after planning. Review it, then rerun setup. Nothing applied."),
            command_result(Run(Tool, ["db", "query", "--project-ref", Ref,
                "--file", maps:get(schema, Plan)], Root))
    end.

command_result({0, _}) ->
    io:put_chars("Database setup completed: guarded schema creation or matching existing schema. Complete the Auth settings above, then start the app.\n"), 0;
command_result({timeout, _}) ->
    fail("Supabase CLI timed out. The result is unknown; inspect the database, then rerun guarded setup. Provider output is hidden to protect credentials.");
command_result(_) ->
    fail("Supabase CLI setup failed. Check CLI login, project permissions and the schema drift guard separately. The result may be unknown; guarded setup can be rerun. Provider output is hidden to protect credentials.").

command(Name, Args, Root) ->
    Tool = case os:find_executable(Name) of
        false -> fail("Install the Supabase CLI and authenticate with supabase login. Nothing applied.");
        Path -> Path
    end,
    try open_port({spawn_executable, Tool}, [binary, exit_status, use_stdio,
            stderr_to_stdout, {cd, Root}, {args, Args}]) of
        Port -> collect(Port, [], erlang:monotonic_time(millisecond) + 120000)
    catch _:_ -> {error, <<>>} end.
collect(Port, Acc, Deadline) ->
    Remaining = max(0, Deadline - erlang:monotonic_time(millisecond)),
    receive
        {Port, {data, Data}} -> collect(Port, [Data | Acc], Deadline);
        {Port, {exit_status, Status}} -> {Status, iolist_to_binary(lists:reverse(Acc))}
    after Remaining ->
        try port_close(Port) catch error:badarg -> ok end,
        {timeout, <<>>}
    end.
true_or_fail(true, _) -> ok;
true_or_fail(false, Message) -> fail(Message).
fail(Message) -> throw({cli_error, Message}).

%% Session installation is local and deliberately independent of provider setup.
run_sessions(Root, App, Options) ->
    Local = environment_file(Root),
    Values = maps:from_list([{Name, unicode:characters_to_list(zev_env:get(Name, Default, Local))}
        || {Name, Default} <- [{"SESSION_STORE", ~"memory"}, {"SESSION_DATA_DIR", <<>>},
            {"AUTH_MODE", ~"supabase"}, {"LOCAL_ACCOUNT_DIR", ~"data/development"},
            {"SUPABASE_TOKEN_KEY", <<>>}, {"SUPABASE_TOKEN_KEY_FILE", <<>>}]]),
    Plan = sessions_plan(Root, Values),
    io:format("Local session setup: ~ts~n", [maps:get(directory, Plan)]),
    io:put_chars("Plan: install durable browser sessions and, in Supabase Auth mode, encrypted provider authority tables. Preserve existing tables and records.\n"),
    case maps:get(auth_mode, Plan) of
        local -> io:format("Local accounts use SQLite at ~ts. Install the account schema and keep existing accounts.\n",
            [maps:get(accounts, Plan)]);
        supabase -> case maps:get(key, Plan) of
            direct -> io:put_chars("Provider authority key: configured directly; no key file is created.\n");
            {file, Path} -> io:format("Provider authority key file: ~ts; preserve existing file, or create a missing file with mode 0600 in a private directory.\n", [Path])
        end
    end,
    io:put_chars("Stop the app before applying. Preserve the directory, key and Erlang node identity. This command contacts no provider, sends no email and needs no project reference or management token.\n"
        "To install: bin/zev supabase setup --sessions --apply --offline\n"),
    Config = list_to_atom(App ++ "_config"),
    sessions_execute(Plan, Options, fun() ->
        case code:ensure_loaded(Config) of
            {module, Config} -> ok;
            _ -> fail("The generated configuration module is unavailable. Build the app before session installation.")
        end,
        true_or_fail(erlang:function_exported(Config, install_sessions, 0),
            "The generated config needs install_sessions/0. Update its setup helper before installing sessions."),
        {ok, Before} = file:get_cwd(),
        try
            ok = file:set_cwd(Root),
            Config:install_sessions()
        after file:set_cwd(Before) end
    end).

environment_file(Root) ->
    case code:ensure_loaded(zev_env) of
        {module, zev_env} -> ok;
        _ -> fail("Supabase setup needs the generated app's zev_env dependency. Build its dependencies before setup.")
    end,
    case filelib:is_regular(filename:join(Root, ".env")) of
        true -> zev_env:from_file(filename:join(Root, ".env"));
        false -> #{}
    end.

sessions_plan(Root, Values) ->
    true_or_fail(maps:get("SESSION_STORE", Values, "memory") =:= "mnesia",
        "Set SESSION_STORE=mnesia explicitly before planning durable sessions."),
    Directory = configured_path(Root, maps:get("SESSION_DATA_DIR", Values, "")),
    Mode = case maps:get("AUTH_MODE", Values, "supabase") of
        "supabase" -> supabase;
        "local" -> local;
        _ -> fail("AUTH_MODE must be supabase or local.")
    end,
    Plan = #{directory => Directory, auth_mode => Mode},
    case Mode of
        local ->
            Accounts = configured_path(Root, maps:get("LOCAL_ACCOUNT_DIR", Values, "data/development")),
            Plan#{key => none, accounts => filename:join(Accounts, "accounts.sqlite3")};
        supabase ->
            Key = case {maps:get("SUPABASE_TOKEN_KEY", Values, ""),
                    maps:get("SUPABASE_TOKEN_KEY_FILE", Values, "")} of
                {"", ""} -> fail("Configure SUPABASE_TOKEN_KEY_FILE outside SESSION_DATA_DIR, or an existing SUPABASE_TOKEN_KEY, before session setup.");
                {"", File} ->
                    Path = configured_path(Root, File),
                    true_or_fail(not lists:prefix(filename:split(real_path(Directory, 32)),
                        filename:split(real_path(Path, 32))),
                        "Keep SUPABASE_TOKEN_KEY_FILE outside SESSION_DATA_DIR."),
                    {file, Path};
                {_, ""} -> direct;
                _ -> fail("Configure one provider key source: SUPABASE_TOKEN_KEY or SUPABASE_TOKEN_KEY_FILE.")
            end,
            Plan#{key => Key}
    end.

configured_path(Root, Value) ->
    true_or_fail(Value =/= "" andalso not lists:member(0, Value),
        "Configure a nonempty storage/key path without null bytes."),
    filename:join(normalize_parts(filename:split(filename:absname(Value, Root)), [])).

normalize_parts([], Acc) -> lists:reverse(Acc);
normalize_parts(["." | Rest], Acc) -> normalize_parts(Rest, Acc);
normalize_parts([".." | Rest], [_ | [_ | _] = Parent]) -> normalize_parts(Rest, Parent);
normalize_parts([".." | Rest], Acc) -> normalize_parts(Rest, Acc);
normalize_parts([Part | Rest], Acc) -> normalize_parts(Rest, [Part | Acc]).

real_path(_, 0) -> fail("Storage/key paths contain too many symlinks.");
real_path(Path, Limit) ->
    Parent = filename:dirname(Path),
    case Parent =:= Path of
        true -> Path;
        false ->
            Resolved = filename:join(real_path(Parent, Limit), filename:basename(Path)),
            case file:read_link(Resolved) of
                {ok, Target} -> real_path(configured_path(filename:dirname(Resolved), Target), Limit - 1);
                _ -> Resolved
            end
    end.

sessions_execute(Plan, Options, Install) ->
    true_or_fail(not maps:is_key(project_ref, Options),
        "--sessions is local; omit --project-ref."),
    case {maps:get(apply, Options, false), maps:get(dry_run, Options, false)} of
        {false, _} -> 0;
        {true, true} -> fail("--apply and --dry-run cannot be combined.");
        {true, false} ->
            true_or_fail(maps:get(offline, Options, false),
                "Stop the app, then add --offline. Session installation must not open another Erlang process's Mnesia directory."),
            ensure_key(maps:get(key, Plan)),
            try Install() of
                ok -> io:put_chars("Local session/account storage installed. Preserve its directory, key and node identity across restarts.\n"), 0;
                _ -> fail("Session installation failed. Inspect the stopped app's storage configuration; existing keys and data are preserved.")
            catch
                _:_ -> fail("Session installation failed. Inspect the stopped app's storage configuration; existing keys and data are preserved. Details are hidden to protect credentials.")
            end
    end.

ensure_key({file, Path}) ->
    Parent = filename:dirname(Path),
    private_parent(Parent),
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular, mode = Mode}} ->
            true_or_fail(Mode band 8#077 =:= 0, "The existing provider key file must have private permissions (0600). Nothing overwritten.");
        {error, enoent} -> create_key(Path);
        _ -> fail("The provider key path must be a regular private file. Symlinks are refused; nothing overwritten.")
    end;
ensure_key(_) -> ok.

private_parent(Parent) ->
    case file:read_link_info(Parent) of
        {ok, #file_info{type = directory, mode = Mode}} ->
            true_or_fail(Mode band 8#077 =:= 0,
                "The provider key directory must be private (0700). Set its permissions before setup.");
        {error, enoent} ->
            true_or_fail(file:make_dir(Parent) =:= ok,
                "Cannot create the provider key directory. Create its parent directories privately before setup."),
            true_or_fail(file:change_mode(Parent, 8#700) =:= ok,
                "Cannot protect the provider key directory. Nothing generated.");
        _ -> fail("The provider key parent must be a private directory; symlinks are refused.")
    end.

create_key(Path) ->
    case file:open(Path, [write, binary, exclusive]) of
        {ok, Io} ->
            try
                ok = file:change_mode(Path, 8#600),
                {ok, _} = application:ensure_all_started(crypto),
                ok = file:write(Io, base64:encode(crypto:strong_rand_bytes(32))),
                ok = file:sync(Io)
            catch _:_ ->
                file:delete(Path),
                fail("Cannot generate/protect the provider key file. Nothing installed.")
            after file:close(Io) end;
        _ -> fail("Cannot exclusively create the provider key file. Nothing overwritten; rerun setup after checking its private path.")
    end.
