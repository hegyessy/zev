-module(zev_pool_tests).
-include_lib("eunit/include/eunit.hrl").
-behaviour(supervisor).
-export([init/1]).

pool_test_() ->
    Adapters = [zev_sqlite] ++ [zev_postgres || zev_pg_test:enabled()] ++
        [zev_libsql || os:getenv("ZEV_TEST_LIBSQL_PORT") =/= false],
    [{atom_to_list(A) ++ " " ++ atom_to_list(Test), {timeout, 12,
       fun() -> database(A, fun(Opts) -> run(Test, Opts) end) end}}
     || A <- Adapters, Test <- [startup, ownership, scoped, concurrent, abandoned, expired, lost,
                                lost_wait, waiting, authorization, overflow, delayed_offer,
                                late_caller, lost_offer, immediate_timeout, unknown_call, stray, once]].

database(zev_sqlite, Test) ->
    File = filename:join(os:getenv("TMPDIR", "/tmp"), binary:encode_hex(crypto:strong_rand_bytes(12))),
    try Test(#{adapter => zev_sqlite, database => File, models => library:models()})
    after file:delete(File) end;
database(zev_libsql, Test) ->
    Test(#{adapter => zev_libsql, database => zev_libsql_fixture:options(), models => library:models()});
database(zev_postgres, Test) ->
    zev_pg_test:with_schema(fun(Config) ->
        Test(#{adapter => zev_postgres, database => Config, models => library:models()})
    end).

init(Options) ->
    {ok, {#{}, [zev_pool:child_spec(?MODULE, Options)]}}.

setup(#{adapter := A, database := D, models := Models}) ->
    {ok, S} = zev_store:open(A, D, Models),
    try zev_store:migrate(S) after zev_store:close(S) end.

supervised(Opts, Fun) ->
    {ok, Sup} = supervisor:start_link(?MODULE, Opts),
    try Fun() after gen_server:stop(Sup) end.

wait(Fun) -> wait(Fun, 300).
wait(_, 0) -> error({timeout, zev_pool:status(?MODULE)});
wait(Fun, Left) ->
    case Fun(zev_pool:status(?MODULE)) of
        true -> ok;
        false -> timer:sleep(10), wait(Fun, Left - 1)
    end.

ready(Count) ->
    wait(fun({ok, #{idle := N}}) -> N =:= Count; (_) -> false end).

run(startup, Opts) ->
    supervised(Opts, fun() ->
        wait(fun({error, {migration_required, _}}) -> true; (_) -> false end),
        ?assertMatch({error, {migration_required, _}}, borrow(fun(_) -> error(ran) end)),
        ?assertMatch({error, {migration_required, _}}, timed(1000, fun(_) -> error(ran) end)),
        wait(fun(_) ->
            {ok, #{startup := Failures}} = zev_pool:retirements(?MODULE),
            Failures > 0
        end),
        ok = setup(Opts),
        ready(1),
        ?assertEqual({ok, []}, borrow(fun books/1)),
        Old = whereis(?MODULE),
        exit(Old, kill),
        ready(1),
        ?assertNotEqual(Old, whereis(?MODULE)),
        ?assertEqual({ok, []}, borrow(fun books/1))
    end);
run(Test, #{adapter := A, database := Db} = Opts) ->
    ok = setup(Opts),
    Config = case Test of
        concurrent -> Opts#{size => 2};
        expired -> Opts#{timeout => 150};
        overflow -> Opts#{timeout => 10000};
        T when T =:= lost; T =:= lost_wait ->
            Opts#{adapter => zev_lost_reply, database => {A, Db, after_commit}};
        _ -> Opts
    end,
    supervised(Config, fun() ->
        ready(maps:get(size, Config, 1)),
        check(Test)
    end).

borrow(Fun) -> zev_pool:run(?MODULE, Fun).
timed(Ms, Fun) -> zev_pool:run(?MODULE, #{wait => Ms}, Fun).
books(S) -> zev_store:all(S, library_book).
create(S) -> zev_store:create(S, library_book, #{title => ~"Dune"}).

check(ownership) ->
    Parent = self(),
    Old = borrow(fun(S) ->
        ?assertEqual(Parent, self()),
        ?assertEqual({error, busy}, borrow(fun(_) -> error(ran) end)),
        ?assertEqual({error, invalid_lease}, zev_store:close(S)),
        ?assertEqual({error, invalid_lease}, zev_store:migrate(S)),
        spawn(fun() -> Parent ! {other, books(S)} end),
        receive {other, R} -> ?assertEqual({error, invalid_lease}, R) after 1000 -> error(timeout) end,
        S
    end),
    ?assertThrow(oops, borrow(fun(_) -> throw(oops) end)),
    borrow(fun(S) ->
        ?assertEqual({error, invalid_lease}, books(Old)),
        ?assertMatch({{ok, []}, #{queries := 1}}, zev_inspect:trace(S, fun books/1))
    end);
check(scoped) ->
    Old = borrow(fun(S) ->
        {ok, _} = create(S),
        Restricted = zev_store:scope(S, #{library_book => #{available => false}}),
        {ok, []} = books(Restricted),
        Restricted
    end),
    borrow(fun(S) ->
        ?assertEqual({error, invalid_lease}, books(Old)),
        ?assertMatch({ok, [#{title := ~"Dune"}]}, books(S))
    end);
check(concurrent) ->
    {Book, Member} = borrow(fun(S) ->
        {ok, #{id := B}} = create(S),
        {ok, #{id := M}} = zev_store:create(S, library_member, #{name => ~"Ada"}),
        {B, M}
    end),
    Parent = self(),
    Pids = [spawn(fun() ->
        Result = borrow(fun(S) ->
            Parent ! {borrowed, self()},
            receive go -> library:checkout(S, Book, Member, {2026,12,31}) end
        end),
        Parent ! {result, Result}
    end) || _ <- [1,2]],
    [receive {borrowed, P} -> ok after 1000 -> error(timeout) end || P <- Pids],
    ?assertEqual({error, busy}, borrow(fun(_) -> error(ran) end)),
    [P ! go || P <- Pids],
    Results = [receive {result, R} -> R after 2000 -> error(timeout) end || _ <- Pids],
    ?assertMatch([{error, already_borrowed}, {ok, #{book_id := Book}}], lists:sort(Results)),
    ready(2);
check(abandoned) ->
    Parent = self(),
    P = spawn(fun() ->
        borrow(fun(S) -> zev_store:transaction(S, fun(Tx) ->
            {ok, _} = create(Tx),
            Parent ! inserted,
            receive hold -> ok end
        end) end)
    end),
    receive inserted -> exit(P, kill) after 1000 -> error(timeout) end,
    ready(1),
    ?assertEqual({ok, []}, borrow(fun books/1)),
    ?assertMatch({ok, _}, borrow(fun create/1));
check(expired) ->
    ?assertMatch({ok, #{lease_timeout := 0}}, zev_pool:retirements(?MODULE)),
    Result = borrow(fun(S) -> zev_store:transaction(S, fun(Tx) ->
        {ok, _} = create(Tx),
        ready(1),
        ?assertEqual({error, unavailable}, books(Tx)),
        ok
    end) end),
    ?assertEqual({error, unavailable}, Result),
    ?assertMatch({ok, #{lease_timeout := 1, worker_exit := 0}}, zev_pool:retirements(?MODULE)),
    ?assertEqual({ok, []}, borrow(fun books/1));
check(waiting) ->
    Parent = self(),
    Enter = fun(_) -> Parent ! {entered, self()}, ok end,
    Order = borrow(fun(_) ->
        Never = fun(_) -> error(ran) end,
        ?assertEqual({error, busy}, timed(0, Never)),
        ?assertEqual({error, busy}, zev_pool:run(?MODULE, #{}, Never)),
        A = queued(Enter),
        Dead = queued(Never),
        B = queued(Enter),
        exit(Dead, kill),
        await_monitor(Dead, false),
        ?assertEqual({error, busy}, timed(20, Never)),
        C = queued(Enter),
        [A, B, C]
    end),
    [receive {entered, P} -> ?assertEqual(Expected, P) after 2000 -> error(missing_callback) end
     || Expected <- Order],
    ready(1),
    ?assertEqual({ok, []}, borrow(fun books/1));
check(authorization) ->
    Parent = self(),
    %% Treat the member revision as the session generation. Both checks
    %% must be waiting for the only connection before we revoke one.
    Authorize = fun(#{id := Id, '__meta__' := #{revision := Generation}}) ->
        queued(fun(S) ->
            {ok, #{'__meta__' := #{revision := Current}}} = zev_store:get(S, library_member, Id),
            Parent ! {self(), Current =:= Generation}
        end)
    end,
    {Allowed, Revoked} = borrow(fun(S) ->
        {ok, Ada} = zev_store:create(S, library_member, #{name => ~"Ada"}),
        {ok, Sam} = zev_store:create(S, library_member, #{name => ~"Sam"}),
        Readers = {Authorize(Ada), Authorize(Sam)},
        {ok, _} = zev_store:update(S, Sam, #{name => ~"Samuel"}),
        Readers
    end),
    receive {Allowed, A} -> ?assert(A) after 2000 -> error(missing_check) end,
    receive {Revoked, B} -> ?assertNot(B) after 2000 -> error(missing_check) end;
check(overflow) ->
    borrow(fun(_) ->
        Never = fun(_) -> error(ran) end,
        Pids = [queued(Never) || _ <- lists:seq(1, 128)],
        try
            ?assertEqual({error, busy}, timed(1000, Never)),
            %% All original requests are still waiting.
            ?assert(lists:all(fun monitored/1, Pids))
        after
            [exit(P, kill) || P <- Pids],
            [await_monitor(P, false) || P <- Pids]
        end
    end);
check(unknown_call) ->
    Pool = whereis(?MODULE),
    ?assertEqual({error, invalid_request}, gen_server:call(Pool, unexpected)),
    ?assertEqual({error, invalid_request}, gen_server:call(Pool, {wait, invalid})),
    ?assertEqual(Pool, whereis(?MODULE)),
    ?assertEqual({ok, []}, borrow(fun books/1));
check(immediate_timeout) ->
    Worker = borrow(fun({{Pid, _}, _, _}) -> Pid end),
    ok = sys:suspend(Worker),
    try
        ?assertEqual({error, unavailable}, borrow(fun(_) -> error(ran) end)),
        ready(1)
    after
        ok = sys:resume(Worker)
    end,
    ?assertEqual(Worker, borrow(fun({{Pid, _}, _, _}) -> Pid end));
check(delayed_offer) ->
    Worker = borrow(fun({{Pid, _}, _, _}) -> Pid end),
    ok = sys:suspend(Worker),
    try
        ?assertEqual({error, busy}, timed(30, fun(_) -> error(ran) end)),
        ready(1)
    after
        ok = sys:resume(Worker)
    end,
    ?assertEqual(Worker, timed(1000, fun({{Pid, _}, _, _}) -> Pid end));
check(late_caller) ->
    Parent = self(),
    {Worker, Caller} = borrow(fun({{Pid, _}, _, _}) ->
        C = spawn_link(fun() ->
            Result = timed(250, fun(_) -> error(ran) end),
            Parent ! {self(), Result}
        end),
        await_monitor(C, true),
        true = erlang:suspend_process(C),
        {Pid, C}
    end),
    %% A queued reply cannot keep the slot reserved past its deadline.
    try
        ready(1),
        ?assertEqual(Worker, borrow(fun({{Pid, _}, _, _}) -> Pid end))
    after
        true = erlang:resume_process(Caller)
    end,
    receive {Caller, Result} -> ?assertEqual({error, busy}, Result)
    after 1000 -> error(missing_expiry) end,
    ?assertEqual({ok, []}, timed(1000, fun books/1));
check(lost_offer) ->
    Worker = borrow(fun({{Pid, _}, _, _}) -> Pid end),
    ok = sys:suspend(Worker),
    Parent = self(),
    Caller = spawn_link(fun() ->
        Result = timed(4000, fun(_) -> error(ran) end),
        Parent ! {self(), Result}
    end),
    await_monitor(Caller, true),
    exit(Worker, kill),
    receive {Caller, Result} -> ?assertEqual({error, unavailable}, Result)
    after 1000 -> error(missing_failure) end,
    ready(1),
    ?assertEqual({ok, []}, timed(1000, fun books/1));
check(once) ->
    Parent = self(),
    Count = counters:new(1, []),
    [begin
        Result = timed(1000, fun(_) ->
            ?assertEqual(Parent, self()),
            counters:add(Count, 1, 1),
            {error, Reason}
        end),
        ?assertEqual({error, Reason}, Result)
    end || Reason <- [busy, unavailable]],
    ?assertEqual(2, counters:get(Count, 1)),
    ?assertThrow(oops, timed(1000, fun(_) -> throw(oops) end)),
    ready(1);
%% A message outside the pool's protocol is a mistake in the caller. It
%% must not cost the application its pool or the connections in it.
check(stray) ->
    Pool = whereis(?MODULE),
    Workers = process_info(Pool, links),
    [?assertEqual({error, invalid_request}, gen_server:call(?MODULE, Stray))
        || Stray <- [hello, {borrow}, {borrow, soon}, {wait, soon}, {status, 1}]],
    ok = gen_server:cast(?MODULE, hello),
    ?MODULE ! hello,
    ?assertEqual({ok, #{idle => 1, borrowed => 0}}, zev_pool:status(?MODULE)),
    ?assertEqual(Pool, whereis(?MODULE)),
    ?assertEqual(Workers, process_info(Pool, links)),
    ?assertEqual({ok, []}, borrow(fun books/1));
check(lost) ->
    ?assertEqual({error, unavailable}, borrow(fun(S) -> zev_store:transaction(S, fun create/1) end)),
    ready(1),
    ?assertMatch({ok, [#{title := ~"Dune"}]}, borrow(fun books/1));
check(lost_wait) ->
    ?assertEqual({error, unavailable}, timed(1000, fun(S) ->
        zev_store:transaction(S, fun create/1)
    end)),
    ready(1),
    ?assertMatch({ok, [#{title := ~"Dune"}]}, borrow(fun books/1)).

%% Wait for pool admission, independent of scheduler order or machine speed.
queued(Fun) ->
    Pid = spawn(fun() -> timed(8000, Fun) end),
    await_monitor(Pid, true),
    Pid.

monitored(Pid) ->
    {monitors, Monitors} = process_info(whereis(?MODULE), monitors),
    lists:member({process, Pid}, Monitors).

await_monitor(Pid, Expected) ->
    wait(fun(_) -> monitored(Pid) =:= Expected end).

invalid_run_options_test() ->
    [?assertEqual({error, invalid_run_options}, zev_pool:run(?MODULE, Options, fun(_) -> error(ran) end))
     || Options <- [#{wait => -1}, #{wait => infinity}, #{wait => 1.0},
                    #{wait => 16#100000000}, #{wait => 0, typo => true}, []]].

invalid_options_test() ->
    Private = #{connection => #{password => ~"private"}},
    Invalid = #{database => Private, adapter => zev_postgres},
    [?assertEqual({error, invalid_pool_options}, zev_pool:start_link(?MODULE, fun() -> Options end))
        || Options <- [Invalid, Invalid#{models => []}, Invalid#{models => [library_book | Private]},
                       Invalid#{models => [library_book], size => -1}]],
    ?assertEqual({error, pool_setup_failed}, zev_pool:start_link(?MODULE, fun() -> error(Private) end)).
