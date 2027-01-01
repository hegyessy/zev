-module(zev_supabase_sessions_durable_tests).
-include_lib("eunit/include/eunit.hrl").
-export([crash_vm/3]).

-define(TABLE, zev_supabase_durable_test_tokens).
-define(USER, ~"123e4567-e89b-12d3-a456-426614174000").

clock_test() ->
    {ok, C0} = zev_supabase_sessions_clock:start(1000, -500, 900),
    {1100, C1} = zev_supabase_sessions_clock:advance(C0, 800, -400),
    {2000, C2} = zev_supabase_sessions_clock:advance(C1, 2000, -300),
    ?assertMatch({2100, _}, zev_supabase_sessions_clock:advance(C2, 900, -200)),
    ?assertEqual({error, clock_behind}, zev_supabase_sessions_clock:start(900, 0, 1000)).

prewrite_deadline_leaves_authority_available_test() ->
    with_durable(default_handler(), #{}, fun(Authority, _, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"fresh"),
        #{store := {mnesia, Store}, clock := Clock} = sys:get_state(Authority),
        ?assertEqual({error, expired}, zev_supabase_sessions_mnesia:commit(
            Store, #{}, Clock, erlang:monotonic_time(millisecond) - 1)),
        %% The caller has time to enter the transaction but not to get its lock.
        Locker = whereis(mnesia_locker),
        true = erlang:suspend_process(Locker),
        try
            Deadline = erlang:monotonic_time(millisecond) + 250,
            async(expiring, fun() -> gen_server:call(Authority, {request, Deadline, {access, Handle}}) end),
            wait_for_lock_request(Locker, Deadline),
            timer:sleep(max(0, Deadline - erlang:monotonic_time(millisecond) + 1))
        after erlang:resume_process(Locker) end,
        ?assertEqual({error, unavailable}, result(expiring)),
        ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Authority, Handle))
    end).

wait_for_lock_request(Locker, Deadline) ->
    case process_info(Locker, message_queue_len) of
        {message_queue_len, 0} ->
            true = erlang:monotonic_time(millisecond) < Deadline,
            timer:sleep(2),
            wait_for_lock_request(Locker, Deadline);
        _ -> ok
    end.

refresh_deadline_is_local_to_one_login_test() ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(200, tokens(~"late", ~"late-refresh", 3600)) end
    end, 204),
    with_durable(Handler, #{refresh_timeout_ms => 600}, fun(Authority, Config, _) ->
        {ok, Healthy, ?USER} = login(Authority, ~"fresh"),
        {ok, Handle, ?USER} = login(Authority, ~"expiring"),
        Deadline = erlang:monotonic_time(millisecond) + 800,
        async(refresh, fun() -> gen_server:call(Authority, {request, Deadline, {access, Handle}}) end),
        Worker = receive {refresh_started, Pid} -> Pid after 1500 -> error(refresh_not_started) end,
        ?assertEqual({error, unavailable}, result(refresh)),
        Worker ! release,
        ?assertMatch(#{unavailable := false, jobs := Jobs} when map_size(Jobs) =:= 0,
            sys:get_state(Authority)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle)),
        ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Authority, Healthy)),
        Next = restart(Authority, Config),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle)),
        ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Next, Healthy))
    end).

storage_failure_retires_pending_jobs_test() ->
    Parent = self(), Base = default_handler(),
    Handler = fun(Request) ->
        case binary:match(Request, ~"pending@example.test") of
            nomatch -> Base(Request);
            _ ->
                Parent ! {waiting, self()},
                receive release -> Base(Request) after 2000 -> response(503, #{}) end
        end
    end,
    with_durable(Handler, #{}, fun(Authority, _, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"fresh"),
        async(pending, fun() -> login(Authority, ~"pending@example.test") end),
        Worker = receive {waiting, Pid} -> Pid after 1000 -> error(no_worker) end,
        stopped = mnesia:stop(),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:access(Authority, Handle)),
        ?assertEqual({error, unavailable}, result(pending)),
        Worker ! release,
        #{unavailable := true, jobs := Jobs, monitors := Monitors} = sys:get_state(Authority),
        ?assertEqual({0, 0}, {map_size(Jobs), map_size(Monitors)})
    end).

reset_isolates_durable_confirmation_test() ->
    Parent = self(), Base = default_handler(),
    Handler = fun(Request) -> case Request of
        <<"POST /auth/v1/signup", _/binary>> -> response(200, #{~"id" => ?USER});
        <<"POST /auth/v1/recover", _/binary>> -> response(200, #{});
        <<"PUT /auth/v1/user ", _/binary>> ->
            Parent ! {waiting, self()},
            receive release -> response(200, #{~"id" => ?USER}) after 2000 -> response(503, #{}) end;
        _ -> Base(Request)
    end end,
    with_durable(Handler, #{}, fun(Authority, _, _) ->
        Redirect = ~"https://app.example.test/confirm",
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", Redirect),
        {ok, recovery, Handle} = zev_supabase_sessions:confirm(Authority, Flow, ~"code"),
        {ok, Pending} = zev_supabase_sessions:sign_up(Authority, ~"ada@example.test", ~"secret", Redirect),
        async(reset, fun() -> zev_supabase_sessions:reset_password(Authority, Handle, ~"new-password") end),
        Worker = receive {waiting, Pid} -> Pid after 1000 -> error(no_worker) end,
        ?assertEqual({error, unavailable}, zev_supabase_sessions:confirm(Authority, Pending, ~"code")),
        Worker ! release,
        ?assertEqual(ok, result(reset))
    end).

idle_cleanup_and_account_capacity_test() ->
    with_durable(default_handler(), #{max_sessions_per_user => 1}, fun(Authority, Config, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"fresh"),
        Next = restart(Authority, Config),
        Before = mnesia:dirty_read(?TABLE, metadata),
        Next ! cleanup,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, ~"missing")),
        ?assertEqual(Before, mnesia:dirty_read(?TABLE, metadata)),
        ?assertEqual({error, unavailable}, login(Next, ~"fresh")),
        ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Next, Handle)),
        ?assertNotEqual(Before, mnesia:dirty_read(?TABLE, metadata)),
        ok = zev_supabase_sessions:revoke(Next, Handle),
        ?assertMatch({ok, _, ?USER}, login(Next, ~"fresh"))
    end).

restart_rotation_logout_and_ciphertext_test() ->
    with_durable(default_handler(), #{}, fun(Authority, Config, Dir) ->
        {ok, Handle, ?USER} = login(Authority, ~"fresh"),
        ok = zev_supabase_sessions:install(Config),
        Authority2 = restart(Authority, Config),
        ?assertEqual({ok, ?USER, ~"initial-private-access"}, zev_supabase_sessions:access(Authority2, Handle)),
        {ok, Rotating, ?USER} = login(Authority2, ~"expiring"),
        ?assertEqual({ok, ?USER, ~"rotated-private-access"}, zev_supabase_sessions:access(Authority2, Rotating)),
        Authority3 = restart(Authority2, Config),
        ?assertEqual({ok, ?USER, ~"rotated-private-access"}, zev_supabase_sessions:access(Authority3, Rotating)),
        SpecText = iolist_to_binary(io_lib:format("~p", [zev_supabase_sessions:child_spec(Config)])),
        {mnesia, StoreOptions} = maps:get(store, Config),
        KeyText = iolist_to_binary(io_lib:format("~p", [maps:get(key, StoreOptions)])),
        ?assertEqual(nomatch, binary:match(SpecText, KeyText)),
        Status = iolist_to_binary(io_lib:format("~p", [sys:get_status(Authority3)])),
        no_credentials(Status),
        {atomic, Stored} = mnesia:transaction(fun() -> mnesia:foldl(fun(R, A) -> [R | A] end, [], ?TABLE) end),
        no_credentials(term_to_binary(Stored)),
        ok = mnesia:sync_log(),
        {ok, Files} = file:list_dir(Dir),
        lists:foreach(fun(File) -> case file:read_file(filename:join(Dir, File)) of
            {ok, Content} -> no_credentials(Content); _ -> ok end end, Files),
        ok = zev_supabase_sessions:revoke(Authority3, Handle),
        Authority4 = restart(Authority3, Config),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority4, Handle)),
        ?assertMatch({error, {already_started, _}}, zev_supabase_sessions:start_link(Config))
    end).

inflight_refresh_crash_requires_signin_test() ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(200, tokens(~"rotated-private-access", ~"rotated-private-refresh", 3600)) end
    end, 204),
    with_durable(Handler, #{}, fun(Authority, Config, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring"),
        async(refresh, fun() -> zev_supabase_sessions:access(Authority, Handle) end),
        Worker = receive {refresh_started, Pid} -> Pid after 2000 -> error(refresh_not_started) end,
        kill(Authority),
        ?assertEqual({error, unavailable}, result(refresh)),
        {ok, Next} = start(Config),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle)),
        Worker ! release,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle))
    end).

remote_success_storage_failure_and_recovery_test() ->
    Parent = self(),
    Base = default_handler(),
    Handler = fun(Request) -> case binary:match(Request, ~"Bearer rotated-private-access") of
        nomatch -> Base(Request);
        _ ->
            Parent ! {verified_replacement_waiting, self()},
            receive release -> response(200, #{~"id" => ?USER}) end
    end end,
    with_durable(Handler, #{}, fun(Authority, Config, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring"),
        async(refresh, fun() -> zev_supabase_sessions:access(Authority, Handle) end),
        Worker = receive {verified_replacement_waiting, Pid} -> Pid after 2000 -> error(not_waiting) end,
        stopped = mnesia:stop(),
        Worker ! release,
        ?assertEqual({error, unavailable}, result(refresh)),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:access(Authority, Handle)),
        {ok, _} = application:ensure_all_started(mnesia),
        ok = mnesia:wait_for_tables([?TABLE], 1000),
        %% A poisoned authority cannot serve its old in-memory credentials.
        ?assertEqual({error, unavailable}, zev_supabase_sessions:access(Authority, Handle)),
        Next = restart(Authority, Config),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle))
    end).

replacement_log_sync_failure_never_restores_old_tokens_test() ->
    Parent = self(), Base = default_handler(),
    Handler = fun(Request) -> case binary:match(Request, ~"Bearer rotated-private-access") of
        nomatch -> Base(Request);
        _ -> Parent ! {verified_replacement_waiting, self()},
            receive release -> response(200, #{~"id" => ?USER}) end
    end end,
    with_durable(Handler, #{}, fun(Authority, Config, Dir) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring"),
        async(refresh, fun() -> zev_supabase_sessions:access(Authority, Handle) end),
        Worker = receive {verified_replacement_waiting, Pid} -> Pid after 2000 -> error(not_waiting) end,
        ok = sys:suspend(mnesia_monitor),
        try
            Worker ! release,
            wait_sync(100),
            %% Replacement transaction has committed; fail the separate log sync.
            _ = sys:replace_state(mnesia_monitor, fun(MonitorState) ->
                ok = disk_log:close(latest_log), MonitorState
            end)
        after sys:resume(mnesia_monitor) end,
        try
            ?assertEqual({error, unavailable}, result(refresh)),
            ?assertEqual({error, unavailable}, zev_supabase_sessions:access(Authority, Handle))
        after
            %% Restore the owned log resource so ordinary test teardown can close it.
            _ = sys:replace_state(mnesia_monitor, fun(MonitorState) ->
                {ok, latest_log} = disk_log:open([{name, latest_log}, {file, filename:join(Dir, "LATEST.LOG")}]),
                MonitorState
            end)
        end,
        gen_server:stop(Authority), stopped = mnesia:stop(),
        {ok, _} = application:ensure_all_started(mnesia),
        ok = mnesia:wait_for_tables([?TABLE], 1000),
        {ok, Next} = start(Config),
        Result = zev_supabase_sessions:access(Next, Handle),
        ?assert(lists:member(Result, [{error, unauthorized}, {ok, ?USER, ~"rotated-private-access"}]))
    end).
wait_sync(0) -> error(sync_not_reached);
wait_sync(N) ->
    {messages, Messages} = process_info(whereis(mnesia_monitor), messages),
    case lists:any(fun
        ({'$gen_call', _, {sync_log, latest_log}}) -> true;
        (_) -> false
    end, Messages) of
        true -> ok;
        false -> timer:sleep(5), wait_sync(N - 1)
    end.

confirmed_signup_persists_but_recovery_and_password_reset_do_not_restore_logins_test() ->
    Base = default_handler(),
    Handler = fun(Request) -> case Request of
        <<"POST /auth/v1/signup", _/binary>> -> response(200, #{~"id" => ?USER});
        <<"POST /auth/v1/recover", _/binary>> -> response(200, #{});
        <<"PUT /auth/v1/user ", _/binary>> -> response(503, #{});
        _ -> Base(Request)
    end end,
    with_durable(Handler, #{}, fun(Authority, Config, _) ->
        Redirect = ~"https://application.example.test/auth/confirm",
        {ok, SignupFlow} = zev_supabase_sessions:sign_up(Authority, ~"ada@example.test", ~"password", Redirect),
        {ok, signup, Login, ?USER} = zev_supabase_sessions:confirm(Authority, SignupFlow, ~"signup-code"),
        Next = restart(Authority, Config),
        ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Next, Login)),
        {ok, Flow} = zev_supabase_sessions:recover(Next, ~"ada@example.test", Redirect),
        {ok, recovery, Recovery} = zev_supabase_sessions:confirm(Next, Flow, ~"recovery-code"),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:reset_password(Next, Recovery, ~"new-password")),
        Last = restart(Next, Config),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Last, Login)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:reset_password(Last, Recovery, ~"new-password")),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:confirm(Last, Flow, ~"recovery-code"))
    end).

original_absolute_deadline_survives_new_configuration_test() ->
    with_durable(default_handler(), #{idle_timeout_ms => 2000, absolute_timeout_ms => 180},
        fun(Authority, Config, _) ->
            {ok, Handle, ?USER} = login(Authority, ~"fresh"),
            Next = restart(Authority, Config#{absolute_timeout_ms => 10000}),
            ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Next, Handle)),
            timer:sleep(220),
            ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle))
        end).

logout_during_refresh_survives_crash_test() ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(200, tokens(~"rotated-private-access", ~"rotated-private-refresh", 3600)) end
    end, 503),
    with_durable(Handler, #{}, fun(Authority, Config, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring"),
        async(refresh, fun() -> zev_supabase_sessions:access(Authority, Handle) end),
        Worker = receive {refresh_started, Pid} -> Pid after 2000 -> error(not_waiting) end,
        ?assertEqual(ok, zev_supabase_sessions:revoke(Authority, Handle)),
        ?assertEqual({error, unauthorized}, result(refresh)),
        kill(Authority),
        {ok, Next} = start(Config),
        Worker ! release,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle))
    end).

logout_storage_failure_is_not_acknowledged_test() ->
    with_durable(default_handler(), #{}, fun(Authority, Config, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"fresh"),
        stopped = mnesia:stop(),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:revoke(Authority, Handle)),
        {ok, _} = application:ensure_all_started(mnesia),
        ok = mnesia:wait_for_tables([?TABLE], 1000),
        Next = restart(Authority, Config),
        %% No logout acknowledgment was issued, so the prior committed row remains.
        ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Next, Handle)),
        ?assertEqual(ok, zev_supabase_sessions:revoke(Next, Handle))
    end).

expiry_during_downtime_test() ->
    with_durable(default_handler(), #{idle_timeout_ms => 100, absolute_timeout_ms => 300},
        fun(Authority, Config, _) ->
            {ok, Handle, ?USER} = login(Authority, ~"fresh"),
            gen_server:stop(Authority), timer:sleep(150),
            {ok, Next} = start(Config),
            ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle))
        end),
    with_durable(default_handler(), #{idle_timeout_ms => 2000, absolute_timeout_ms => 100},
        fun(Authority, Config, _) ->
            {ok, Handle, ?USER} = login(Authority, ~"fresh"),
            gen_server:stop(Authority), timer:sleep(150),
            {ok, Next} = start(Config),
            ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Next, Handle))
        end).

wrong_key_origin_and_corruption_fail_closed_test() ->
    with_durable(default_handler(), #{}, fun(Authority, Config, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"fresh"),
        gen_server:stop(Authority),
        {mnesia, Store} = maps:get(store, Config),
        ?assertMatch({error, {supabase_sessions_not_ready, storage_key_schema_or_origin}},
            start(Config#{store => {mnesia, Store#{key => crypto:strong_rand_bytes(32)}}})),
        Client = maps:get(client, Config),
        ?assertMatch({error, {supabase_sessions_not_ready, storage_key_schema_or_origin}},
            start(Config#{client => Client#{port => maps:get(port, Client) + 1}})),
        Key = crypto:hash(sha256, Handle),
        [{zev_supabase_token_row, _, #{envelope := {Nonce, Cipher, Tag}} = Value}] =
            mnesia:dirty_read(?TABLE, {handle, Key}),
        <<Byte, Tail/binary>> = Tag,
        mnesia:dirty_write(?TABLE, {zev_supabase_token_row, {handle, Key},
            Value#{envelope => {Nonce, Cipher, <<(Byte bxor 1), Tail/binary>>}}}),
        ?assertMatch({error, {supabase_sessions_not_ready, storage_key_schema_or_origin}}, start(Config)),
        ?assertError({invalid_option, supabase_sessions, {store, key}, required},
            zev_supabase_sessions:start_link(Config#{store => {mnesia, maps:remove(key, Store)}}))
    end).

backward_clock_fails_startup_test() ->
    with_durable(default_handler(), #{}, fun(Authority, Config, _) ->
        gen_server:stop(Authority),
        {mnesia, Store0} = maps:get(store, Config), Key = maps:get(key, Store0),
        Store = Store0#{key => fun() -> Key end},
        {ok, _} = zev_supabase_sessions_mnesia:commit(Store, #{},
            {erlang:system_time(millisecond) + 60000, erlang:monotonic_time(millisecond)},
            erlang:monotonic_time(millisecond) + 1000),
        ?assertEqual({error, {supabase_sessions_not_ready, clock_behind}}, start(Config))
    end).

missing_incompatible_and_capacity_test_() -> {timeout, 10, fun() ->
    with_durable(default_handler(), #{max_sessions => 1}, fun(Authority, Config, _) ->
        {ok, Handle, ?USER} = login(Authority, ~"fresh"),
        ?assertEqual({error, unavailable}, login(Authority, ~"fresh")),
        ?assertEqual(ok, zev_supabase_sessions:revoke(Authority, Handle)),
        %% Remote best-effort logout may still reserve the bounded job slot.
        wait_jobs(Authority, 50),
        ?assertMatch({ok, _, ?USER}, login(Authority, ~"fresh")),
        gen_server:stop(Authority),
        {atomic, ok} = mnesia:write_table_property(?TABLE, {zev_supabase_sessions_schema, 99}),
        ?assertMatch({error, {supabase_sessions_not_ready, storage_key_schema_or_origin}}, start(Config)),
        ?assertError({supabase_sessions_setup, ?TABLE, check_directory_key_schema_and_table},
            zev_supabase_sessions:install(Config)),
        {atomic, ok} = mnesia:delete_table(?TABLE),
        ?assertMatch({error, {supabase_sessions_not_ready, storage_key_schema_or_origin}}, start(Config))
    end)
end}.

%% Three fresh VM lifetimes share only the external key, directory and node identity.
%% halt(flush=false) skips the application/Mnesia shutdown lifecycle.
acknowledged_login_and_revoke_survive_abrupt_vm_stop_test_() -> {timeout, 20, fun() ->
    zev_supabase_test_tls:with_server(default_handler(), fun(Client) ->
        Dir = temp_dir(),
        try
            Config = config(Client, #{}),
            Encoded = base64:encode(term_to_binary(Config)),
            ?assertEqual(17, run_vm(Dir, Encoded, "login")),
            ?assertEqual(17, run_vm(Dir, Encoded, "revoke")),
            ?assertEqual(17, run_vm(Dir, Encoded, "check"))
        after file:del_dir_r(Dir) end
    end)
end}.
crash_vm(Directory, Encoded, Mode) ->
    Config = binary_to_term(base64:decode(Encoded)),
    application:set_env(mnesia, dir, Directory),
    ok = zev_supabase_sessions:install(Config),
    {ok, Authority} = zev_supabase_sessions:start_link(Config),
    HandleFile = filename:join(Directory, "browser-handle"),
    case Mode of
        "login" -> {ok, Handle, ?USER} = login(Authority, ~"fresh"), ok = file:write_file(HandleFile, Handle);
        "revoke" -> {ok, Handle} = file:read_file(HandleFile),
            {ok, ?USER, _} = zev_supabase_sessions:access(Authority, Handle),
            ok = zev_supabase_sessions:revoke(Authority, Handle);
        "check" -> {ok, Handle} = file:read_file(HandleFile),
            {error, unauthorized} = zev_supabase_sessions:access(Authority, Handle)
    end,
    erlang:halt(17, [{flush, false}]).
run_vm(Dir, Encoded, Mode) ->
    Erl = filename:join([code:root_dir(), "bin", "erl"]),
    Paths = lists:usort([filename:dirname(code:which(?MODULE)), filename:dirname(code:which(zev_supabase_sessions))]),
    Eval = lists:flatten(io_lib:format("zev_supabase_sessions_durable_tests:crash_vm(~tp, ~tp, ~tp).", [Dir, Encoded, Mode])),
    Port = open_port({spawn_executable, Erl}, [binary, exit_status, stderr_to_stdout,
        {args, ["+S", "2", "-noshell", "-pa" | Paths] ++ ["-eval", Eval]}]),
    vm_result(Port, <<>>).
vm_result(Port, Output) -> receive
    {Port, {data, Data}} -> vm_result(Port, <<Output/binary, Data/binary>>);
    {Port, {exit_status, Status}} ->
        case Status of 17 -> 17; _ -> error({child_vm_failed, Status, Output}) end
    after 5000 -> port_close(Port), error(child_vm_timeout)
end.

with_durable(Handler, Options, Test) ->
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        no = mnesia:system_info(is_running),
        Previous = application:get_env(mnesia, dir), Dir = temp_dir(),
        application:set_env(mnesia, dir, Dir), Config = config(Client, Options),
        try
            ok = zev_supabase_sessions:install(Config),
            {ok, Authority} = start(Config), Test(Authority, Config, Dir)
        after
            case whereis(?TABLE) of undefined -> ok; Pid -> gen_server:stop(Pid) end,
            mnesia:stop(),
            case Previous of undefined -> application:unset_env(mnesia, dir);
                {ok, Old} -> application:set_env(mnesia, dir, Old) end,
            file:del_dir_r(Dir)
        end
    end).
config(Client, Options) -> maps:merge(#{client => Client, name => ?TABLE,
    store => {mnesia, #{table => ?TABLE, key => <<42:256>>}}}, Options).
start(Config) ->
    Parent = self(), Ref = make_ref(),
    spawn(fun() ->
        process_flag(trap_exit, true), Result = zev_supabase_sessions:start_link(Config),
        case Result of {ok, Pid} -> unlink(Pid); _ -> ok end,
        Parent ! {Ref, Result}
    end),
    receive {Ref, Result} -> Result after 3000 -> error(start_timeout) end.
restart(Authority, Config) -> gen_server:stop(Authority), {ok, Next} = start(Config), Next.
kill(Pid) -> Ref = monitor(process, Pid), exit(Pid, kill),
    receive {'DOWN', Ref, process, Pid, killed} -> ok after 2000 -> error(kill_timeout) end.
temp_dir() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-supabase-tokens-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir), Dir.
wait_jobs(_, 0) -> error(jobs_not_finished);
wait_jobs(Authority, N) -> case map_size(maps:get(jobs, sys:get_state(Authority))) of
    0 -> ok; _ -> timer:sleep(5), wait_jobs(Authority, N - 1) end.
no_credentials(Bytes) -> lists:foreach(fun(Token) -> ?assertEqual(nomatch, binary:match(Bytes, Token)) end,
    [~"initial-private-access", ~"initial-private-refresh", ~"rotated-private-access", ~"rotated-private-refresh"]).
login(Authority, Email) -> zev_supabase_sessions:establish(Authority, Email, ~"private-password").
default_handler() -> handler(fun(_) -> response(200,
    tokens(~"rotated-private-access", ~"rotated-private-refresh", 3600)) end, 503).
handler(Refresh, Logout) -> fun(Request) -> case Request of
    <<"GET /auth/v1/user ", _/binary>> -> response(200, #{~"id" => ?USER});
    <<"POST /auth/v1/logout", _/binary>> -> response(Logout, #{});
    _ -> case binary:match(Request, ~"grant_type=refresh_token") of
        nomatch ->
            Seconds = case binary:match(Request, ~"expiring") of nomatch -> 3600; _ -> 10 end,
            response(200, tokens(~"initial-private-access", ~"initial-private-refresh", Seconds));
        _ -> Refresh(Request)
    end
end end.
tokens(Access, Refresh, Seconds) -> #{~"access_token" => Access, ~"refresh_token" => Refresh,
    ~"expires_at" => erlang:system_time(second) + Seconds}.
response(Status, Body) -> zev_supabase_test_tls:reply(Status, Body).
async(Tag, Fun) -> Parent = self(), spawn(fun() -> Parent ! {result, Tag, Fun()} end).
result(Tag) -> receive {result, Tag, Value} -> Value after 3000 -> error({missing_result, Tag}) end.
