%% Can a replacement query actually get a connection?
-module(reads_pool).
-moduledoc false.
-export([run/0]).

run() ->
    {ok, _} = application:ensure_all_started(zev_sqlite),
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "reads-" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(10)))),
    ok = file:make_dir(Dir),
    try
        File = filename:join(Dir, "pool.sqlite3"),
        seed(File),
        {ok, Pid} = zev_pool:start_link(read_pool, fun() ->
            #{models => [board_card], database => File, size => 4}
        end),
        try
            [trial(N, Policy, Round) || N <- [1, 4], Round <- lists:seq(1, 4),
                Policy <- [replace, overlap, wait, drain]],
            [surge(N, Wait, R) || N <- [25,128], Wait <- [0,150], R <- lists:seq(1,4)],
            [departure(R) || R <- lists:seq(1,4)]
        after gen_server:stop(Pid) end
    after file:del_dir_r(Dir) end.

seed(File) ->
    {ok, Db} = zev_store:open(File, [board_card]),
    try
        ok = zev_store:migrate(Db),
        {ok, _} = zev_store:create(Db, board_card,
            #{title => ~"new", lane => ~"todo", changed => 1})
    after ok = zev_store:close(Db) end.

trial(N, Policy, Round) ->
    idle(now_ms() + 3000),
    Parent = self(),
    Owners = [spawn_link(fun() -> owner(Parent, Policy) end) || _ <- lists:seq(1, N)],
    [receive borrowed -> ok after 1000 -> error(missing_lease) end || _ <- Owners],
    {ok, #{borrowed := N}} = zev_pool:status(read_pool),
    T = now_ms(),
    [Pid ! replace || Pid <- Owners],
    Results = [receive {done, R, At} -> {R, At - T} after 2000 -> error(stuck) end || _ <- Owners],
    receive intermediate -> error(queued_read_ran) after 0 -> ok end,
    Last = lists:max([Ms || {_, Ms} <- Results]),
    idle(now_ms() + 3000),
    Counts = lists:foldl(fun({K, _}, Acc) -> Acc#{K := maps:get(K, Acc) + 1} end,
        #{ready => 0, busy => 0, unavailable => 0}, Results),
    io:format("~ts~n", [json:encode(Counts#{n => N, policy => Policy, round => Round,
        last_answer_ms => Last, all_idle_ms => now_ms() - T})]).

owner(Parent, Policy) ->
    Limit = case Policy of replace -> 1; drain -> drain; _ -> 2 end,
    Old = latest:start(fun() ->
        zev_pool:run(read_pool, fun(Db) ->
            ready = query(Db),
            Parent ! borrowed,
            timer:sleep(75),
            old
        end)
    end, 1000, latest:new(Limit)),
    receive replace -> ok end,
    Slot = case Policy of
        %% Record intermediate input while A still owns the lease.
        drain -> latest:start(fun() -> Parent ! intermediate end, 1000, Old);
        _ -> Old
    end,
    Wait = case Policy of wait -> 150; _ -> 0 end,
    New = latest:start(fun() ->
        zev_pool:run(read_pool, #{wait => Wait}, fun query/1)
    end, 1000, Slot),
    {Outcome, Left} = result(New),
    Status = case Outcome of {error, Reason} -> Reason; ready -> ready end,
    Parent ! {done, Status, now_ms()},
    %% Keep the owner mounted until any ignored read returns its lease.
    case Policy of
        overlap -> drain(Left);
        wait -> drain(Left);
        _ -> ok
    end.

drain(Slot) ->
    case process_info(self(), monitors) of
        {monitors, []} -> ok;
        _ ->
            receive
                Msg -> {pending, _} = latest:handle_info(Msg, Slot)
            after 1200 -> error(stranded)
            end
    end.

result(Slot) ->
    receive
        Msg ->
            case latest:handle_info(Msg, Slot) of
                {done, {ok, Value}, Next} -> {Value, Next};
                {pending, Next} -> result(Next)
            end
    after 1500 -> error(missing_reply) end.

query(Db) ->
    {ok, [#{title := ~"new"}]} = zev_store:all(Db, board_card, #{where => #{lane => ~"todo"}}),
    ready.

idle(Deadline) ->
    case zev_pool:status(read_pool) of
        {ok, #{idle := 4}} -> ok;
        _ -> true = now_ms() < Deadline, timer:sleep(2), idle(Deadline)
    end.

now_ms() -> erlang:monotonic_time(millisecond).


%% New independent requests exceed pool capacity. One invocation each.
surge(N, Wait, Round) ->
    idle(now_ms() + 3000),
    Parent = self(),
    T = now_ms(),
    Owners = [spawn_link(fun() ->
        Slot = latest:start(fun() ->
            zev_pool:run(read_pool, #{wait => Wait}, fun(Db) ->
                timer:sleep(20), query(Db)
            end)
        end, 1000, latest:new(drain)),
        {Outcome, _} = result(Slot),
        Parent ! {completed, Outcome}
    end) || _ <- lists:seq(1, N)],
    Success = lists:sum([receive
        {completed, ready} -> 1;
        {completed, {error, busy}} -> 0
    after 2000 -> error(missing_request) end || _ <- Owners]),
    idle(now_ms() + 3000),
    io:format("~ts~n", [json:encode(#{policy => surge, round => Round, n => N, wait_ms => Wait,
        ready => Success, busy => N - Success, all_idle_ms => now_ms() - T})]).

departure(Round) ->
    idle(now_ms() + 3000),
    Parent = self(),
    Owners = [spawn(fun() ->
        _ = latest:start(fun() ->
            zev_pool:run(read_pool, fun(Db) ->
                ready = query(Db),
                Parent ! holding,
                receive never -> ok end
            end)
        end, 1500, latest:new(drain)),
        receive never -> ok end
    end) || _ <- lists:seq(1, 4)],
    [receive holding -> ok after 1000 -> error(missing_borrower) end || _ <- Owners],
    T = now_ms(),
    [exit(Pid, kill) || Pid <- Owners],
    idle(now_ms() + 3000),
    ready = zev_pool:run(read_pool, fun query/1),
    io:format("~ts~n", [json:encode(#{policy => departure, n => 4, round => Round,
        all_idle_ms => now_ms() - T})]).
