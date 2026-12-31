%% Exercise the actual source owners, notification hub and snapshot reads.
%% No HTTP, browser rendering or simulated delays in the consumers.
-module(pulse_bench).
-moduledoc false.
-export([run/0]).

-define(SAMPLES, 2000).
-define(READERS, 96).

run() ->
    [trial(Window, Scope) || Window <- [0, 20], Scope <- [all, one]].

trial(Window, Scope) ->
    Sources = [pulse_bench_a, pulse_bench_b, pulse_bench_c],
    Owners = [begin
        {ok, Pid} = pulse_feed:start_link(Source, Window, false),
        Pid
    end || Source <- Sources],
    try
        Parent = self(),
        Readers = [spawn_link(fun() ->
            Watched = case Scope of
                all -> Sources;
                one -> [lists:nth(1 + I rem length(Sources), Sources)]
            end,
            {ok, Signal, _} = zev_events:subscribe(pulse_feed:topics(Watched)),
            Initial = [pulse_feed:read(S) || S <- Watched],
            Parent ! {self(), ready},
            Result = watch(Signal, Watched, Initial, 0, 0, 0),
            Parent ! {self(), Result}
        end) || I <- lists:seq(0, ?READERS - 1)],
        [ready = await(Pid) || Pid <- Readers],
        Writers = [spawn_link(fun() ->
            receive go -> ok end,
            Timings = [submit(S, N) || N <- lists:seq(1, ?SAMPLES)],
            Parent ! {self(), {clock(), Timings}}
        end) || S <- Sources],
        Start = clock(),
        [Pid ! go || Pid <- Writers],
        {Finished, Latencies} = lists:unzip([await(Pid) || Pid <- Writers]),
        Results = [await(Pid) || Pid <- Readers],
        Ingest = lists:max(Finished) - Start,
        LastReader = lists:max([T || {T, _, _, _} <- Results]),
        Reads = lists:sum([N || {_, N, _, _} <- Results]),
        Changes = lists:sum([N || {_, _, N, _} <- Results]),
        Times = lists:sort(lists:append(Latencies)),
        #{window_ms => Window, scope => atom_to_binary(Scope), sources => length(Sources),
          records => length(Times), readers => length(Readers), verified => length(Results),
          ingest_ms => Ingest / 1000, records_per_second => round(1000000 * length(Times) / Ingest),
          record_p95_us => lists:nth(ceil(0.95 * length(Times)), Times),
          last_reader_ms => (LastReader - Start) / 1000,
          wakeups => lists:sum([N || {_, _, _, N} <- Results]),
          snapshot_reads => Reads, changed_sections => Changes, reads_per_change => Reads / Changes}
    after
        [gen_server:stop(Pid) || Pid <- Owners]
    end.

await(Pid) ->
    receive {Pid, Result} -> Result after 15000 -> error({timeout, Pid}) end.

clock() -> erlang:monotonic_time(microsecond).

submit(Source, Value) ->
    Start = clock(),
    ok = pulse_feed:record(Source, Value),
    clock() - Start.

watch(Signal, Sources, Previous, Reads, Changes, Wakes) ->
    receive zev_events_changed -> ok end,
    ok = zev_events:acknowledge(Signal),
    Current = [pulse_feed:read(S) || S <- Sources],
    New = length([ok || {Old, View} <- lists:zip(Previous, Current), Old =/= View]),
    case lists:all(fun complete/1, Current) of
        true -> {clock(), Reads + length(Current), Changes + New, Wakes + 1};
        false -> watch(Signal, Sources, Current, Reads + length(Current), Changes + New, Wakes + 1)
    end.

complete(#{count := ?SAMPLES, latest := ?SAMPLES, sum := Sum, samples := History}) ->
    true = Sum =:= ?SAMPLES * (?SAMPLES + 1) div 2,
    true = History =:= lists:seq(?SAMPLES, ?SAMPLES - 47, -1);
complete(_) -> false.
