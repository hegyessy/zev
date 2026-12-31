%% All boats use the same join, move and wakeup protocol as Live workers.
%% The driver does not pay for HTTP, HTML or browser rendering.
-module(world_bench).
-moduledoc false.
-export([run/0]).

run() ->
    [trial(Name, N, Active, Spread) || {Name, N, Active, Spread} <- [
        {hot, 1024, 1024, false}, {spread, 1024, 1024, true},
        {hot, 4096, 4096, false}, {spread, 4096, 4096, true},
        {hot, 4096, 64, false}, {spread, 4096, 64, true}]].

trial(Name, N, Active, Spread) ->
    idle(0),
    Parent = self(),
    Boats = [spawn_link(fun() ->
        Zone = case Spread of true -> (I - 1) rem 16; false -> 0 end,
        {Guest, Zone, 7, 3, _} = View = world_map:join(Zone, 7, 3),
        Parent ! joined,
        {{Guest, Zone, 7, 3, _} = Last, Reads} = sail(View, Parent, 0),
        Parent ! {report, Last, Reads},
        receive stop -> ok end
    end) || I <- lists:seq(1, N)],
    [receive joined -> ok after 5000 -> error(join_timeout) end || _ <- Boats],
    Before = idle(N),
    %% Every move crosses a boundary. All boats return to the start after
    %% twelve moves. With 64 scouts only zones 0 and 1 should change.
    Movers = case Spread andalso Active < N of
        true -> lists:sublist([P || {I,P} <- lists:enumerate(Boats), I rem 16 =:= 1], Active);
        false -> lists:sublist(Boats, Active)
    end,
    [P ! reset || P <- Boats],
    Start = now_us(),
    [P ! go || P <- Movers],
    Samples = lists:append([receive {done, Latencies} -> Latencies
        after 10000 -> error(move_timeout) end || _ <- Movers]),
    Elapsed = now_us() - Start,
    After = idle(N),
    Settled = now_us() - Start,
    Moves = length(Samples),
    Moves = 12 * Active,
    Moves = maps:get(moves, After) - maps:get(moves, Before),
    Expected = world_map:zones(),
    PerZone = case Spread of true -> N div 16; false -> N end,
    N = PerZone * map_size(Expected),
    [P ! report || P <- Boats],
    Reports = [receive {report, V, Reads} -> {V, Reads}
        after 5000 -> error(report_timeout) end || _ <- Boats],
    lists:foreach(fun({{_, Z, 7, 3, {_, Per, Cells} = Snapshot}, ReadCount}) ->
        true = (ReadCount > 0) =:= (Active =:= N orelse Z < 2),
        PerZone = Per,
        #{{7, 3} := PerZone} = Cells,
        1 = map_size(Cells),
        Snapshot = maps:get(Z, Expected)
    end, Reports),
    Reads = lists:sum([C || {_, C} <- Reports]),
    Reads = maps:get(wakeups, After) - maps:get(wakeups, Before),
    Reached = length([ok || {_, C} <- Reports, C > 0]),
    true = Reached =:= case Spread andalso Active < N of true -> 2 * PerZone; false -> N end,
    [P ! stop || P <- Boats],
    #{zones := 0} = idle(0),
    #{distribution => atom_to_binary(Name), players => N, movers => Active,
        moves => Moves, moves_per_second => round(Moves * 1000000 / Elapsed),
        move_p95_us => lists:nth(ceil(Moves * 0.95), lists:sort(Samples)),
        commit_us => Elapsed, settled_us => Settled, matching => N,
        peer_targets => maps:get(peer_targets, After) - maps:get(peer_targets, Before),
        notified_players => Reached, wakeups => Reads}.

now_us() -> erlang:monotonic_time(microsecond).

idle(N) -> idle(N, now_us() + 5000000).
idle(N, Deadline) ->
    case world_map:stats() of
        #{players := N, waiting := 0, dirty := 0} = Counts -> Counts;
        _ ->
            true = now_us() < Deadline,
            timer:sleep(1),
            idle(N, Deadline)
    end.

sail(View, Parent, Reads) ->
    receive
        world_changed -> sail(world_map:read(), Parent, Reads + 1);
        reset -> sail(View, Parent, 0);
        go ->
            {Last, Times} = lists:foldl(fun(Dir, {_, Acc}) ->
                Start = now_us(),
                Next = world_map:move(Dir),
                {Next, [now_us() - Start | Acc]}
            end, {View, []}, lists:flatten(lists:duplicate(6, [east, west]))),
            Parent ! {done, Times},
            sail(Last, Parent, Reads);
        report -> {View, Reads}
    end.
