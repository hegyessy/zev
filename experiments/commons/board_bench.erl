%% Measure simultaneous callers of the same command path as Live. Keep connection
%% setup, validation reads, process creation and the cold reload outside timing.
-module(board_bench).
-moduledoc false.
-export([run/0]).

run() ->
    [trial(N, Mode) || N <- [8, 32, 128], Mode <- [separate, same]].

trial(N, Mode) ->
    Path = filename:join(commons:data_dir(), atom_to_list(Mode) ++ integer_to_list(N) ++ ".sqlite"),
    {ok, Pid} = board_store:start_link(board_trial, Path, ~"test"),
    [{ok, I} = board_store:edit(board_trial, editor, {create, integer_to_binary(I)})
        || I <- lists:seq(7, N)],
    {N, _} = board_store:read(board_trial),
    Rounds = 10,
    Accepted = case Mode of same -> 1; separate -> N end,
    Bursts = [burst(N, Mode, Accepted) || _ <- lists:seq(1, Rounds)],
    Snapshot = board_store:read(board_trial),
    true = element(1, Snapshot) =:= N + Rounds * Accepted,
    ok = gen_server:stop(Pid),
    {ok, Fresh} = board_store:start_link(board_trial, Path, ~"test"),
    Snapshot = board_store:read(board_trial),
    ok = gen_server:stop(Fresh),
    {Elapsed, Samples} = lists:unzip(Bursts),
    Times = lists:sort(lists:append(Samples)),
    Total = lists:sum(Elapsed),
    #{workload => atom_to_binary(Mode), writers => N, rounds => Rounds,
      accepted => Rounds * Accepted, conflicts => Rounds * (N - Accepted),
      attempts_per_s => round(Rounds * N * 1000000 / Total),
      commits_per_s => round(Rounds * Accepted * 1000000 / Total),
      p95_us => lists:nth(ceil(length(Times) * 0.95), Times), worst_us => lists:last(Times),
      reloaded_cards => N, version => element(1, Snapshot)}.

burst(N, Mode, Accepted) ->
    {V, Cards} = board_store:read(board_trial),
    Targets = case Mode of separate -> Cards; same -> lists:duplicate(N, hd(Cards)) end,
    Parent = self(),
    Workers = [spawn_link(fun() ->
        Parent ! {ready, self()},
        receive go -> ok end,
        Reply = board_store:edit(board_trial, editor, {move, Id, Rev, next(From)}),
        Parent ! {finished, self(), Reply, erlang:monotonic_time(microsecond)}
    end) || {Id, Rev, From, _} <- Targets],
    [receive {ready, P} -> ok after 5000 -> error(no_writer) end || P <- Workers],
    Start = erlang:monotonic_time(microsecond),
    [P ! go || P <- Workers],
    Results = [receive {finished, P, Reply, Time} -> {Reply, Time - Start}
        after 10000 -> error(writer_timeout) end || P <- Workers],
    Accepted = length([ok || {{ok, _}, _} <- Results]),
    true = N - Accepted =:= length([ok || {{error, conflict}, _} <- Results]),
    {After, Current} = board_store:read(board_trial),
    true = After =:= V + Accepted,
    lists:foreach(fun
        ({Before, Before}) when Mode =:= same, Before =/= hd(Cards) -> ok;
        ({{Id, Old, Lane, Title}, {Id, New, Changed, Title}}) ->
            true = New =/= Old andalso Changed =:= next(Lane)
    end, lists:zip(Cards, Current)),
    Times = [T || {_, T} <- Results],
    {lists:max(Times), Times}.

next(~"todo") -> ~"doing";
next(~"doing") -> ~"done";
next(~"done") -> ~"todo".
