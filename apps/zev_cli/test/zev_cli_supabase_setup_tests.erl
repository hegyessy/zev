-module(zev_cli_supabase_setup_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

parse_test() ->
    ?assertEqual({supabase_setup, #{}}, zev_cli:parse(["supabase", "setup"])),
    ?assertEqual({supabase_setup, #{apply => true, project_ref => ref()}},
        zev_cli:parse(["supabase", "setup", "--apply", "--project-ref", ref()])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <-
        [["supabase", "setup", "--apply"],
         ["supabase", "setup", "--apply", "--project-ref", ref(), "--dry-run"],
         ["supabase", "setup", "--project-ref", ref(), "--project-ref", ref()],
         ["supabase", "setup", "--url", url()],
         ["supabase", "setup", "--origin", "https://example.com"],
         ["supabase", "setup", "--secret-key", "secret"]]].

plan_and_target_test() -> with_schema(fun(Root) ->
    P = zev_cli_supabase_setup:plan(Root, #{}, environment()),
    ?assertEqual(ref(), maps:get(project_ref, P)),
    Never = fun(_, _, _) -> error(provider_was_called) end,
    ?assertEqual(0, zev_cli_supabase_setup:execute(P, #{}, Never)),
    ?assertEqual(0, zev_cli_supabase_setup:execute(P, #{dry_run => true}, Never)),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:plan(Root,
        #{project_ref => "bbbbbbbbbbbbbbbbbbbb"}, environment())),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:execute(P,
        #{apply => true, project_ref => "bbbbbbbbbbbbbbbbbbbb"}, Never)),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:execute(P#{sql => ~"unsafe SQL"},
        #{apply => true, project_ref => ref()}, Never))
end).

url_and_origin_test() -> with_schema(fun(Root) ->
    [?assertThrow({cli_error, _}, zev_cli_supabase_setup:plan(Root,
        #{}, (environment())#{"SUPABASE_URL" => URL})) || URL <-
        ["http://" ++ ref() ++ ".supabase.co", url() ++ ".evil.test",
         "https://secret@" ++ ref() ++ ".supabase.co", url() ++ "?secret=hidden"]],
    [?assertThrow({cli_error, _}, zev_cli_supabase_setup:plan(Root,
        #{}, (environment())#{"APP_ORIGIN" => Origin})) || Origin <-
        ["http://example.com", "https://secret@example.com", "https://example.com/path",
         "https://example.com?secret=hidden", "https://example.com#fragment",
         "https://example.com/", "https://example.com:0", "https://example.com:65536",
         "https://", "https://-example.com", "https://example..com"]],
    [?assertEqual(Origin, maps:get(origin,
        zev_cli_supabase_setup:plan(Root, #{}, (environment())#{"APP_ORIGIN" => Origin}))) ||
        Origin <- ["https://example.com", "https://example.com:65535", "http://[::1]:8080"]]
end).

%% The project reference is read out of this URL and handed to the Supabase CLI.
url_ending_in_a_newline_test() -> with_schema(fun(Root) ->
    [?assertThrow({cli_error, _}, zev_cli_supabase_setup:plan(Root,
        #{}, (environment())#{"SUPABASE_URL" => URL})) || URL <- [url() ++ "\n", url() ++ "/\n"]],
    ?assertEqual(ref(), maps:get(project_ref,
        zev_cli_supabase_setup:plan(Root, #{}, (environment())#{"SUPABASE_URL" => url() ++ "/"})))
end).

apply_arguments_test() -> with_schema(fun(Root) ->
    P = zev_cli_supabase_setup:plan(Root, #{}, environment()),
    erase(setup_commands),
    Runner = fun(_, Args, Cwd) ->
        ?assertEqual(Root, Cwd),
        put(setup_commands, [Args | case get(setup_commands) of undefined -> []; X -> X end]),
        case Args of ["db", "query", "--help"] -> {0, ~"--project-ref --file"};
            _ -> {0, ~"private provider response"} end
    end,
    ?assertEqual(0, zev_cli_supabase_setup:execute(P,
        #{apply => true, project_ref => ref()}, Runner)),
    ?assertEqual([["db", "query", "--project-ref", ref(), "--file", maps:get(schema, P)],
        ["db", "query", "--help"]], get(setup_commands)),
    erase(setup_commands)
end).

redacted_failure_test() ->
    Secret = ~"sbp_private password=private confirmation=private",
    [try zev_cli_supabase_setup:command_result(Result) of _ -> error(expected_failure)
     catch throw:{cli_error, Message} ->
        ?assertEqual(nomatch, binary:match(iolist_to_binary(Message), ~"sbp_private")),
        ?assertEqual(nomatch, binary:match(iolist_to_binary(Message), ~"password=private"))
     end || Result <- [{1, Secret}, {timeout, Secret}, {error, Secret}]].

schema_edit_after_plan_test() -> with_schema(fun(Root) ->
    P = zev_cli_supabase_setup:plan(Root, #{}, environment()),
    Runner = fun(_, ["db", "query", "--help"], _) ->
        ok = file:write_file(maps:get(schema, P), ~"changed after plan"),
        {0, ~"--project-ref --file"};
        (_, _, _) -> error(provider_was_called)
    end,
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:execute(P,
        #{apply => true, project_ref => ref()}, Runner))
end).

older_cli_cannot_apply_test() -> with_schema(fun(Root) ->
    P = zev_cli_supabase_setup:plan(Root, #{}, environment()),
    Runner = fun(_, ["db", "query", "--help"], _) -> {0, ~"old CLI help"};
        (_, _, _) -> error(provider_was_called) end,
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:execute(P,
        #{apply => true, project_ref => ref()}, Runner))
end).

session_commands_test() ->
    ?assertEqual({supabase_setup, #{sessions => true}},
        zev_cli:parse(["supabase", "setup", "--sessions"])),
    ?assertEqual({supabase_setup, #{sessions => true, apply => true, offline => true}},
        zev_cli:parse(["supabase", "setup", "--sessions", "--apply", "--offline"])).

session_plan_test() -> with_schema(fun(Root) ->
    Values = session_values(),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:sessions_plan(Root,
        Values#{"SESSION_STORE" => "memory"})),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:sessions_plan(Root,
        Values#{"SUPABASE_TOKEN_KEY_FILE" => "data/../data/development/key"})),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:sessions_plan(Root,
        Values#{"SUPABASE_TOKEN_KEY" => "synthetic-direct"})),
    Accounts = filename:absname("other/accounts.sqlite3", Root),
    ?assertMatch(#{auth_mode := local, key := none, accounts := Accounts},
        zev_cli_supabase_setup:sessions_plan(Root,
            Values#{"AUTH_MODE" => "local", "LOCAL_ACCOUNT_DIR" => "other"})),
    ?assertMatch(#{auth_mode := local, key := none},
        zev_cli_supabase_setup:sessions_plan(Root,
            Values#{"AUTH_MODE" => "local", "LOCAL_ACCOUNT_DIR" => "data/development"}))
end).

session_key_install_repeat_test() -> with_schema(fun(Root) ->
    P = zev_cli_supabase_setup:sessions_plan(Root, session_values()),
    {file, Path} = maps:get(key, P),
    Never = fun() -> error(installer_was_called) end,
    ?assertEqual(0, zev_cli_supabase_setup:sessions_execute(P, #{}, Never)),
    ?assertNot(filelib:is_file(Path)),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:sessions_execute(P,
        #{apply => true}, Never)),
    ?assertNot(filelib:is_file(Path)),
    ?assertEqual(0, zev_cli_supabase_setup:sessions_execute(P,
        #{apply => true, offline => true}, fun() -> ok end)),
    {ok, Encoded} = file:read_file(Path),
    ?assertEqual(32, byte_size(base64:decode(Encoded))),
    {ok, Info} = file:read_file_info(Path),
    ?assertEqual(8#600, Info#file_info.mode band 8#777),
    {ok, ParentInfo} = file:read_file_info(filename:dirname(Path)),
    ?assertEqual(8#700, ParentInfo#file_info.mode band 8#777),
    ?assertEqual(0, zev_cli_supabase_setup:sessions_execute(P,
        #{apply => true, offline => true}, fun() -> ok end)),
    ?assertEqual({ok, Encoded}, file:read_file(Path))
end).

session_installer_error_is_private_test() -> with_schema(fun(Root) ->
    P = zev_cli_supabase_setup:sessions_plan(Root,
        (session_values())#{"SUPABASE_TOKEN_KEY_FILE" => "", "SUPABASE_TOKEN_KEY" => "synthetic-direct"}),
    try zev_cli_supabase_setup:sessions_execute(P,
        #{apply => true, offline => true}, fun() -> throw({cli_error, "secret-token-bytes"}) end) of
        _ -> error(expected_failure)
    catch throw:{cli_error, Message} ->
        ?assertEqual(nomatch, binary:match(iolist_to_binary(Message), ~"secret-token-bytes"))
    end
end).

session_symlinks_test() -> with_schema(fun(Root) ->
    Secrets = filename:join(Root, "secrets"),
    ok = file:make_dir(Secrets),
    ok = file:change_mode(Secrets, 8#700),
    ok = file:make_symlink(Secrets, filename:join(Root, "store-alias")),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:sessions_plan(Root,
        (session_values())#{"SESSION_DATA_DIR" => "store-alias"})),
    Existing = filename:join(Secrets, "existing"),
    ok = file:write_file(Existing, ~"synthetic-preserved"),
    ok = file:make_symlink(Existing, filename:join(Secrets, "supabase-token.key")),
    P = zev_cli_supabase_setup:sessions_plan(Root, session_values()),
    ?assertThrow({cli_error, _}, zev_cli_supabase_setup:sessions_execute(P,
        #{apply => true, offline => true}, fun() -> error(installer_was_called) end)),
    ?assertEqual({ok, ~"synthetic-preserved"}, file:read_file(Existing))
end).

session_values() -> #{"SESSION_STORE" => "mnesia", "SESSION_DATA_DIR" => "data/development",
    "SUPABASE_TOKEN_KEY_FILE" => "secrets/supabase-token.key"}.

ref() -> "aaaaaaaaaaaaaaaaaaaa".
url() -> "https://" ++ ref() ++ ".supabase.co".
environment() -> #{"SUPABASE_URL" => url(), "APP_ORIGIN" => "http://127.0.0.1:8080"}.
with_schema(Fun) ->
    Root = filename:join("/tmp", "zev-setup-command-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Path = filename:join(Root, "priv/migrations/001_private_todos.sql"),
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, ~"-- zev setup: guarded private todos v1\n"),
    try Fun(Root) after file:del_dir_r(Root) end.
