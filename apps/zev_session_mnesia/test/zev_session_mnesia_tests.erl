-module(zev_session_mnesia_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zev_session/include/zev_session_store_contract.hrl").

contract_test_() -> tests(fun start/1).

clock_test() ->
    {ok, C0} = zev_session_mnesia_clock:start(1000, -500, 900),
    {1100, C1} = zev_session_mnesia_clock:advance(C0, 800, -400),
    {2000, C2} = zev_session_mnesia_clock:advance(C1, 2000, -300),
    ?assertMatch({2100, _}, zev_session_mnesia_clock:advance(C2, 900, -200)),
    ?assertEqual({error, clock_behind}, zev_session_mnesia_clock:start(900, 0, 1000)),
    ?assertMatch({ok, _}, zev_session_mnesia_clock:start(1000, 0, 1000)).

worker_restart_and_install_test() -> with_store(#{}, fun(S) ->
    {ok, Saved} = create(S, 1),
    ok = zev_session_mnesia:install(options()),
    ?assertEqual({ok, Saved}, call(S, {load, key(1)})),
    gen_server:stop(zev_session_test_rows),
    {ok, Pid} = zev_session_mnesia:start_link(options()),
    unlink(Pid),
    ?assertEqual({ok, Saved}, call(S, {load, key(1)}))
end).

database_restart_and_outage_test() -> with_store(#{}, fun(S) ->
    {ok, Saved} = create(S, 1),
    stopped = mnesia:stop(),
    ?assertEqual({error, unavailable}, call(S, {save, key(1), 1, #{secret => <<"not saved">>}})),
    ?assertEqual(lists:duplicate(3, {error, unavailable}),
        queued(lists:duplicate(3, {load, key(1)}))),
    {ok, _} = application:ensure_all_started(mnesia),
    ok = mnesia:wait_for_tables([zev_session_test_rows], 1000),
    ?assertEqual(lists:duplicate(3, {ok, Saved}), queued(lists:duplicate(3, {load, key(1)})))
end).

startup_failures_test_() -> {timeout, 10, fun() -> with_store(#{}, fun(_) ->
    gen_server:stop(zev_session_test_rows),
    {atomic, ok} = mnesia:write_table_property(zev_session_test_rows, {zev_session_schema, 99}),
    ?assertMatch({error, {session_store_not_ready, zev_session_test_rows,
        incompatible_table_or_nonlocal_schema}}, start_unlinked(options())),
    ?assertError({session_store_setup, zev_session_test_rows, incompatible_table_or_nonlocal_schema},
        zev_session_mnesia:install(options())),
    {atomic, ok} = mnesia:delete_table(zev_session_test_rows),
    ?assertMatch({error, {session_store_not_ready, zev_session_test_rows,
        table_unavailable_run_install}}, start_unlinked(options())),
    ?assertNot(lists:member(zev_session_test_rows, mnesia:system_info(tables))),
    stopped = mnesia:stop(),
    ?assertEqual({error, {session_store_not_ready, zev_session_test_rows, mnesia_not_running}},
        start_unlinked(options()))
end) end}.

backward_clock_startup_test() -> with_store(#{}, fun(_) ->
    gen_server:stop(zev_session_test_rows),
    mnesia:dirty_write(zev_session_test_rows, {zev_session_row, metadata,
        #{count => 0, high_water => erlang:system_time(millisecond) + 60000}}),
    ok = zev_session_mnesia:install(options()),
    ?assertEqual({error, {session_store_clock_behind, zev_session_test_rows}}, start_unlinked(options())),
    Fresh = (options())#{table => fresh_test_rows},
    ok = zev_session_mnesia:install(Fresh),
    {ok, Worker} = zev_session_mnesia:start_link(Fresh),
    gen_server:stop(Worker),
    ?assertEqual({error, {session_store_clock_behind, zev_session_test_rows}}, start_unlinked(options()))
end).

single_authority_test() -> with_store(#{}, fun(_) ->
    ?assertMatch({error, {already_started, _}}, zev_session_mnesia:start_link(options()))
end).

internal_load_group_is_not_a_store_operation_test() -> with_store(#{}, fun(S) ->
    Deadline = erlang:monotonic_time(millisecond) + 5000,
    ?assertEqual({error, invalid}, call(S, {loads, [{Deadline, key(1)}]}))
end).

queued_loads_share_bounded_commits_test() -> with_store(#{cleanup_interval_ms => 60000}, fun(S) ->
    {ok, Saved} = create(S, 1),
    with_sync_count(fun() ->
        Replies = queued([{load, key(1)} || _ <- lists:seq(1, 300)]),
        ?assertEqual(lists:duplicate(300, {ok, Saved}), Replies),
        %% At most 128 queued loads share each durability barrier. No sleeps or
        %% throughput threshold determine whether this optimization works.
        ?assertEqual(3, sync_count())
    end)
end).

queued_loads_preserve_mutation_order_test() -> with_store(#{cleanup_interval_ms => 60000}, fun(S) ->
    {ok, Original} = create(S, 1),
    Csrf = token(),
    [Before, Saved, AfterSave, Renewed, OldKey, NewKey, Revoked, AfterRevoke] = queued([
        {load, key(1)}, {save, key(1), 1, #{name => ~"Ada"}}, {load, key(1)},
        {renew, key(1), 2, key(2), #{name => ~"Grace"}, Csrf},
        {load, key(1)}, {load, key(2)}, {revoke, key(2)}, {load, key(2)}]),
    ?assertEqual({ok, Original}, Before),
    ?assertMatch({ok, #{version := 2, data := #{name := ~"Ada"}}}, Saved),
    ?assertEqual(Saved, AfterSave),
    ?assertMatch({ok, #{version := 1, data := #{name := ~"Grace"}, csrf := Csrf}}, Renewed),
    ?assertEqual(not_found, OldKey),
    ?assertEqual(Renewed, NewKey),
    ?assertEqual(ok, Revoked),
    ?assertEqual(not_found, AfterRevoke)
end).

expired_load_does_not_abort_healthy_group_test() -> with_store(#{cleanup_interval_ms => 60000}, fun(S) ->
    {ok, Saved} = create(S, 1),
    Expired = erlang:monotonic_time(millisecond) - 1,
    Live = Expired + 5000,
    with_sync_count(fun() ->
        ?assertEqual([{error, unavailable}, {ok, Saved}, {error, unavailable}],
            queued_at([{Expired, {load, key(1)}}, {Live, {load, key(1)}},
                {Expired, {load, key(999)}}])),
        ?assertEqual(1, sync_count())
    end),
    with_sync_count(fun() ->
        ?assertEqual([{error, unavailable}, {error, unavailable}],
            queued_at([{Expired, {load, key(1)}}, {Expired, {load, key(999)}}])),
        ?assertEqual(0, sync_count())
    end)
end).

expired_queued_mutation_test() -> with_store(#{}, fun(S) ->
    Deadline = erlang:monotonic_time(millisecond) - 1,
    ?assertEqual({error, unavailable}, gen_server:call(zev_session_test_rows,
        {request, Deadline, {create, key(1), #{}, token()}})),
    ?assertEqual(not_found, call(S, {load, key(1)}))
end).

expiry_after_lock_wait_test() -> with_store(#{idle_timeout_ms => 80}, fun(S) ->
    {ok, _} = create(S, 1),
    Parent = self(), Tag = make_ref(),
    Holder = spawn(fun() ->
        mnesia:transaction(fun() ->
            [_] = mnesia:read(zev_session_test_rows, {session, key(1)}, read),
            Parent ! {Tag, locked},
            receive release -> ok after 2000 -> error(timeout) end
        end)
    end),
    receive {Tag, locked} -> ok after 1000 -> error(timeout) end,
    spawn(fun() -> Parent ! {Tag, call(S, {save, key(1), 1, #{late => true}})} end),
    timer:sleep(120),
    Holder ! release,
    receive {Tag, Result} ->
        %% Mnesia may exhaust its bounded contention retries before release.
        ?assert(lists:member(Result, [{error, conflict}, {error, unavailable}]))
    after 2000 -> error(timeout) end,
    ?assertEqual(not_found, call(S, {load, key(1)}))
end).

grouped_load_expiry_after_lock_wait_test() -> with_store(#{idle_timeout_ms => 80}, fun(S) ->
    {ok, _} = create(S, 1),
    Parent = self(), Tag = make_ref(),
    Holder = spawn(fun() ->
        mnesia:transaction(fun() ->
            mnesia:write_lock_table(zev_session_test_rows),
            Parent ! {Tag, locked},
            receive release -> ok after 2000 -> error(timeout) end
        end)
    end),
    receive {Tag, locked} -> ok after 1000 -> error(timeout) end,
    spawn(fun() -> Parent ! {Tag, queued([{load, key(1)}, {load, key(1)}])} end),
    timer:sleep(120),
    Holder ! release,
    receive {Tag, Replies} ->
        [?assert(lists:member(Reply, [not_found, {error, unavailable}])) || Reply <- Replies]
    after 2000 -> error(timeout) end,
    ?assertEqual(not_found, call(S, {load, key(1)}))
end).

redaction_test() -> with_store(#{}, fun(S) ->
    {ok, _} = call(S, {create, key(1), #{secret => <<"private-session-value">>}, token()}),
    Status = iolist_to_binary(io_lib:format("~p", [sys:get_status(zev_session_test_rows)])),
    ?assertEqual(nomatch, binary:match(Status, <<"private-session-value">>)),
    Pid = whereis(zev_session_test_rows),
    ok = sys:suspend(Pid),
    Pid ! {credentials, <<"private-session-value">>},
    ?assertEqual({messages, []}, process_info(Pid, messages)),
    ok = sys:resume(Pid)
end).

concurrent_capacity_test() -> with_store(#{max_sessions => 1}, fun(S) ->
    Results = race([fun() -> create(S, N) end || N <- lists:seq(1, 20)]),
    ?assertEqual(1, length([ok || {ok, _} <- Results])),
    ?assertEqual(19, length([full || {error, full} <- Results]))
end).

concurrent_retirement_test() -> with_store(#{}, fun(S) ->
    [begin
        {ok, _} = create(S, N),
        Results = race([fun() -> call(S, {revoke, key(N)}) end,
            fun() -> call(S, {save, key(N), 1, #{late => true}}) end,
            fun() -> call(S, {touch, key(N), 1}) end]),
        ?assert(lists:member(ok, Results)),
        ?assertEqual(not_found, call(S, {load, key(N)})),
        ?assertEqual({error, conflict}, call(S, {save, key(N), 1, #{}}))
    end || N <- lists:seq(1, 20)],
    {ok, _} = create(S, 21),
    Renewals = race([fun() -> call(S, {renew, key(21), 1, key(N), #{}, token()}) end || N <- [22, 23]]),
    ?assertEqual(1, length([ok || {ok, _} <- Renewals])),
    ?assertEqual(1, length([conflict || {error, conflict} <- Renewals])),
    ?assertEqual(not_found, call(S, {load, key(21)}))
end).

bounded_cleanup_test() -> with_store(#{cleanup_interval_ms => 60000}, fun(S) ->
    %% Populate expired rows atomically without timing 260 individual fsyncs.
    Table = zev_session_test_rows,
    {atomic, ok} = mnesia:transaction(fun() ->
        [begin
            Row = #{data => #{}, csrf => token(), version => 1, absolute => 1, deadline => 1},
            mnesia:write(Table, {zev_session_row, {session, key(N)}, Row}, write),
            mnesia:write(Table, {zev_session_row, {expiry, 1, key(N)}, true}, write)
        end || N <- lists:seq(1, 260)],
        mnesia:write(Table, {zev_session_row, metadata, #{count => 260, high_water => 0}}, write)
    end),
    ?assertEqual(lists:duplicate(16, not_found), queued(lists:duplicate(16, {load, key(999)}))),
    ?assertEqual(132, stored_count()),
    ?assertEqual(not_found, call(S, {load, key(999)})),
    ?assertEqual(4, stored_count()),
    ?assertEqual(not_found, call(S, {load, key(999)})),
    ?assertEqual(0, stored_count()),
    ?assertEqual(1, mnesia:table_info(Table, size))
end).

queued(Operations) ->
    Deadline = erlang:monotonic_time(millisecond) + 5000,
    queued_at([{Deadline, Op} || Op <- Operations]).
queued_at(Requests) ->
    Pid = whereis(zev_session_test_rows),
    ok = sys:suspend(Pid),
    Refs = try
        [begin
            Ref = make_ref(),
            Pid ! {'$gen_call', {self(), Ref}, {request, Deadline, Op}},
            Ref
        end || {Deadline, Op} <- Requests]
    after ok = sys:resume(Pid) end,
    [receive {Ref, Reply} -> Reply after 5000 -> error(load_reply_timeout) end || Ref <- Refs].
with_sync_count(Fun) ->
    Pid = whereis(zev_session_test_rows),
    %% Enable counts only for this test's fabricated session values. Production
    %% workers retain sensitive-process protection.
    sys:replace_state(Pid, fun(State) -> process_flag(sensitive, false), State end),
    1 = erlang:trace_pattern({mnesia, sync_log, 0}, true, [call_count]),
    try Fun()
    after
        erlang:trace_pattern({mnesia, sync_log, 0}, false, [call_count]),
        sys:replace_state(Pid, fun(State) -> process_flag(sensitive, true), State end)
    end.
sync_count() ->
    {call_count, Count} = erlang:trace_info({mnesia, sync_log, 0}, call_count), Count.

stored_count() ->
    [{zev_session_row, metadata, #{count := Count}}] = mnesia:dirty_read(zev_session_test_rows, metadata), Count.
race(Funs) ->
    Parent = self(), Tag = make_ref(),
    [spawn(fun() -> Parent ! {Tag, F()} end) || F <- Funs],
    [receive {Tag, Result} -> Result after 5000 -> error(timeout) end || _ <- Funs].
options() -> #{table => zev_session_test_rows}.
start(Options) ->
    no = mnesia:system_info(is_running),
    Previous = application:get_env(mnesia, dir),
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-session-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    application:set_env(mnesia, dir, Dir),
    Config = maps:merge(options(), Options),
    ok = zev_session_mnesia:install(Config),
    {ok, Pid} = zev_session_mnesia:start_link(Config),
    unlink(Pid),
    {zev_session_mnesia, zev_session_test_rows, fun() ->
        case whereis(zev_session_test_rows) of undefined -> ok; _ -> gen_server:stop(zev_session_test_rows) end,
        mnesia:stop(),
        case Previous of undefined -> application:unset_env(mnesia, dir);
            {ok, Value} -> application:set_env(mnesia, dir, Value) end,
        file:del_dir_r(Dir)
    end}.
with_store(Options, Test) ->
    {_, _, Cleanup} = S = start(Options),
    try Test(S) after Cleanup() end.
start_unlinked(Config) ->
    Parent = self(), Ref = make_ref(),
    spawn(fun() -> process_flag(trap_exit, true), Parent ! {Ref, zev_session_mnesia:start_link(Config)} end),
    receive {Ref, Result} -> Result after 3000 -> error(timeout) end.
