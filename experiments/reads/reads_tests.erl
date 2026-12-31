-module(reads_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

ordering_test_() ->
    [{binary_to_list(Path) ++ " " ++ atom_to_list(Test), fun() ->
        ets:insert(probes, {gate, self()}),
        try scenario(Test, Path) after ets:delete(probes, gate) end
    end} || Path <- [~"/otp", ~"/helper"],
             Test <- [late, burst, report, cancel, remount, denied, failed]].

scenario(late, Path) ->
    {A, First} = begin_read(~"old", mount(Path, ~"search")),
    {B, Both} = begin_read(~"new", First),
    New = release(B, Both),
    assert_new(New),
    ?assert(is_process_alive(A)),
    Final = release(A, New),
    assert_new(Final),
    ?assertEqual(html(New), html(Final)),
    clean();
scenario(burst, Path) ->
    {A, First} = begin_read(~"old", mount(Path, ~"search")),
    {B, Both} = begin_read(~"slow", First),
    Queued = lists:foldl(fun run/2, Both, [~"1", ~"2", ~"3", ~"new"]),
    %% No callback has consumed DOWN. No third worker may have started.
    {ok, Next} = reads:handle_info(down(), Queued),
    C = running(~"new"),
    ?assertNot(is_process_alive(A)),
    ?assert(is_process_alive(B)),
    assert_new(release(B, release(C, Next))),
    clean();
scenario(report, Path) ->
    {A, First} = begin_read(~"old", mount(Path, ~"report")),
    Queued = run(~"new", First),
    {ok, Next} = reads:handle_info(down(), Queued),
    B = running(~"new"),
    ?assertNot(is_process_alive(A)),
    assert_new(release(B, Next)),
    clean();
scenario(cancel, Path) ->
    {A, First} = begin_read(~"old", mount(Path, ~"report")),
    A ! release,
    Result = down(),
    {ok, Cancelled} = reads:handle_event(~"cancel", #{}, First),
    {ok, Final} = reads:handle_info(Result, Cancelled),
    ?assertMatch(#{status := cancelled, value := <<>>}, Final),
    clean();
scenario(remount, Path) ->
    {A, _} = begin_read(~"old", mount(Path, ~"search")),
    A ! release,
    Reply = down(),
    {B, Fresh} = begin_read(~"new", mount(Path, ~"search")),
    ?assertEqual({ok, Fresh}, reads:handle_info(Reply, Fresh)),
    assert_new(release(B, Fresh)),
    clean();
scenario(denied, Path) ->
    {A, First} = begin_read(~"old", mount(Path, ~"report")),
    %% Model a captured authorization generation that no longer matches.
    Revoked = release(A, First#{access := {0, allowed}}),
    ?assertMatch(#{status := denied, value := <<>>}, Revoked),
    clean();
scenario(failed, Path) ->
    {A, First} = begin_read(~"old", mount(Path, ~"search")),
    {B, Both} = begin_read(~"fail", First),
    Failed = release(A, release(B, Both)),
    ?assertMatch(#{status := failed, value := <<>>}, Failed),
    clean().

mount(Path, Kind) ->
    {ok, S} = reads:mount(#{request => #{path => Path}, live => #{connected => false, region => Kind}}),
    S.

run(Q, S) ->
    {ok, Next} = reads:handle_event(~"run", #{~"q" => Q}, S),
    ?assertMatch(#{status := loading, value := <<>>}, Next),
    Next.

begin_read(Q, S) ->
    Next = run(Q, S),
    {running(Q), Next}.

running(Q) ->
    receive {running, K, Pid} -> ?assertEqual(Q, K), Pid after 1500 -> error(missing_worker) end.

release(Pid, S) ->
    Pid ! release,
    {ok, Next} = reads:handle_info(down(), S),
    Next.

down() ->
    receive {'DOWN', _, process, _, _} = Msg -> Msg after 1500 -> error(missing_down) end.

html(S) -> iolist_to_binary(reads:render(S)).

assert_new(S) ->
    ?assertMatch(#{status := ready, query := ~"new", value := <<"new ", _/binary>>}, S).

clean() ->
    ?assertEqual({monitors, []}, process_info(self(), monitors)),
    receive {running, _, _} -> error(extra_read); {'DOWN', _, _, _, _} -> error(extra_reply)
    after 0 -> ok end.

death_test_() ->
    [{atom_to_list(Why), fun() -> death(Why) end} || Why <- [normal, kill, guard, worker, timeout]].

death(Why) ->
    Test = self(),
    Owner = spawn(fun() ->
        Timeout = case Why of timeout -> 200; _ -> 3000 end,
        {Guard, _} = read_guard:start(fun() ->
            Test ! {running, hold, self()},
            receive never -> ok end
        end, erlang:monotonic_time(millisecond) + Timeout),
        Test ! {guard, Guard},
        receive
            stop -> ok;
            {'DOWN', _, process, Guard, Reason} ->
                Test ! {result, read_guard:outcome(Reason), process_info(self(), monitors)}
        end
    end),
    Worker = running(hold),
    Guard = receive {guard, G} -> G after 1000 -> error(no_guard) end,
    Watches = [monitor(process, P) || P <- [Owner, Guard, Worker]],
    case Why of
        normal -> Owner ! stop;
        kill -> exit(Owner, kill);
        guard -> exit(Guard, kill), expect(failed);
        worker -> exit(Worker, kill), expect(failed);
        timeout -> expect(timeout)
    end,
    [receive {'DOWN', Ref, process, _, _} -> ok after 1000 -> error(leak) end || Ref <- Watches],
    clean().

expect(Result) ->
    receive {result, Result, {monitors, []}} -> ok after 1000 -> error(bad_outcome) end.

limits_test() ->
    lists:foreach(fun({Fun, Outcome}) ->
        Slot = latest:start(Fun, 1000, latest:new(1)),
        ?assertMatch({done, Outcome, _}, latest:handle_info(down(), Slot)),
        clean()
    end, [{fun() -> binary:copy(~"a", 20000) end, too_large},
          {fun() -> lists:seq(1, 2000000) end, failed},
          {fun() -> throw(secret) end, failed},
          {fun() -> 42 end, {ok, 42}}]).

input_test_() ->
    [{binary_to_list(Path) ++ " unicode", fun() ->
        ets:insert(probes, {gate, self()}),
        try
            {W, S} = begin_read(binary:copy(~"é", 80), mount(Path, ~"search")),
            Ready = release(W, S),
            ?assertMatch(#{status := ready}, Ready),
            ?assertEqual({ok, Ready}, reads:handle_event(~"cancel", #{}, Ready)),
            {A, Waiting} = begin_read(~"old", Ready),
            {ok, Invalid} = reads:handle_event(~"run", #{~"q" => binary:copy(~"🚲", 41)}, Waiting),
            {ok, Final} = reads:handle_info(down(), Invalid),
            ?assertNot(is_process_alive(A)),
            ?assertMatch(#{status := invalid, value := <<>>}, Final),
            clean()
        after ets:delete(probes, gate) end
    end} || Path <- [~"/helper", ~"/otp", ~"/replace"]].

replace_test() ->
    ets:insert(probes, {gate, self()}),
    try
        {A, S} = begin_read(~"old", mount(~"/replace", ~"search")),
        Queued = run(~"new", S),
        {ok, Next} = reads:handle_info(down(), Queued),
        B = running(~"new"),
        ?assertNot(is_process_alive(A)),
        assert_new(release(B, Next)),
        clean()
    after ets:delete(probes, gate) end.

drain_test_() ->
    [{atom_to_list(Action), fun() ->
        Parent = self(),
        Hold = fun() -> Parent ! {running, hold, self()}, receive release -> old end end,
        Old = latest:start(Hold, 1500, latest:new(drain)),
        A = running(hold),
        Pending = latest:start(fun() -> Parent ! unexpected end, 500, Old),
        Budget = case Action of expire -> 1; _ -> 500 end,
        New = latest:start(fun() -> Parent ! executed, new end, Budget, Pending),
        case Action of
            expire -> timer:sleep(10);
            _ -> ok
        end,
        ?assert(is_process_alive(A)),
        case Action of
            cancel ->
                Stopped = latest:cancel(New),
                ?assertMatch({pending, _}, latest:handle_info(down(), Stopped));
            _ ->
                A ! release,
                {pending, Next} = latest:handle_info(down(), New),
                {done, Result, _} = latest:handle_info(down(), Next),
                case Action of
                    expire -> ?assertEqual(timeout, Result);
                    complete ->
                        ?assertEqual({ok, new}, Result),
                        receive executed -> ok after 500 -> error(missing_read) end
                end
        end,
        receive unexpected -> error(intermediate); executed -> error(extra) after 0 -> ok end,
        clean()
    end} || Action <- [expire, complete, cancel]].
