%% Loopback only. A single simulated account and two deterministic datasets.
-module(reads_data).
-moduledoc false.
-export([init/1, track/1, command/1, access/0, owner/0, read/2, delay/1, count/1]).

init(Args) ->
    persistent_term:put(instrumented, Args =/= []),
    ets:new(account, [named_table, protected]),
    ets:insert(account, {access, {1, allowed}}),
    ets:new(probes, [named_table, public, {write_concurrency, true}]),
    Labels = {~"old", ~"new", ~"slow", ~"retry", ~"focus", ~"fresh", ~"recovered"},
    persistent_term:put(tickets, [
        {N, <<(element(1 + N rem 7, Labels))/binary, " invoice ", (integer_to_binary(N))/binary>>}
        || N <- lists:seq(1, 800)]),
    persistent_term:put(samples, [{element(1 + N rem 7, Labels), (N * 17 rem 499) + N rem 7}
        || N <- lists:seq(1, 7000)]).

access() -> ets:lookup_element(account, access, 2).

owner() -> persistent_term:get(instrumented) andalso ets:insert(probes, {self(), owner}).

%% One writer per owner. Count live guards at each admission, including
%% those whose workers have yet to enter the application read.
track({Pid, _} = Job) ->
    Key = {guards, self()},
    {Active, Peak} = ets:lookup_element(probes, Key, 2, {[], 0}),
    Next = [Pid | [P || P <- Active, is_process_alive(P)]],
    ets:insert(probes, {Key, {Next, max(Peak, length(Next))}}),
    Job.

count(Key) -> ets:update_counter(probes, Key, 1, {Key, 0}).

command("local") -> ets:insert(probes, {gate, 0}), #{local => 1};
command("deny") -> change(denied);
command("allow") -> change(allowed);
command("drop") ->
    %% Close the synthetic document and wake its SSE snapshot reader.
    Ids = [Id || {Id, _, _, _} <- supervisor:which_children(zev_live_workers)],
    [begin
        ok = supervisor:terminate_child(zev_live_workers, Id),
        ok = zev_events:publish({zev_live, Id})
    end || Id <- Ids],
    #{dropped => length(Ids)};
command("kill") ->
    [exit(Pid, kill) || {Pid, owner} <- ets:tab2list(probes)], #{killed => 1};
command("status") ->
    {Reductions, _} = statistics(reductions),
    Base = #{peak => 0, owner => 0, worker => 0, guard => 0, started => 0, finished => 0,
             stale => 0, reductions => Reductions, processes => erlang:system_info(process_count),
             streams => proplists:get_value(active, supervisor:count_children(zev_live_workers))},
    lists:foldl(fun
        ({{guards, Owner} = Key, {Pids, Peak}}, M) ->
            Live = length([P || P <- Pids, is_process_alive(P)]),
            case Live =:= 0 andalso not is_process_alive(Owner) of
                true -> ets:delete(probes, Key), M;
                false -> M#{guard := maps:get(guard, M) + Live, peak := max(Peak, maps:get(peak, M))}
            end;
        ({Pid, Kind}, M) when is_pid(Pid) ->
            case is_process_alive(Pid) of
                true -> M#{Kind := maps:get(Kind, M) + 1};
                false -> ets:delete(probes, Pid), M
            end;
        ({K, N}, M) -> M#{K => N}
    end, Base, ets:tab2list(probes)).

change(Access) ->
    {Epoch, _} = access(),
    ets:insert(account, {access, {Epoch + 1, Access}}),
    zev_events:publish(read_access),
    #{epoch => Epoch + 1}.

delay(~"old") -> 350;
delay(~"slow") -> 350;
delay(~"timeout") -> 5000;
delay(_) -> 25.

read(Kind, Q) ->
    count(started),
    persistent_term:get(instrumented) andalso ets:insert_new(probes, {self(), worker}),
    case ets:lookup(probes, gate) of
        [{gate, 0}] -> ok;
        [{gate, Test}] ->
            Test ! {running, Q, self()},
            receive release -> ok end;
        [] -> timer:sleep(delay(Q))
    end,
    if Q =:= ~"fail" -> error(simulated); true -> ok end,
    Value = calculate(Kind, Q),
    count(finished),
    Value.

calculate(~"search", Q) ->
    Found = [N || {N, Subject} <- persistent_term:get(tickets),
                  Q =:= <<>> orelse binary:match(Subject, Q) =/= nomatch],
    iolist_to_binary([Q, ~" · ", integer_to_binary(length(Found)), ~" tickets ",
        [[~"#", integer_to_binary(N), ~" "] || N <- lists:sublist(Found, 3)]]);
calculate(~"report", Q) ->
    Values = lists:sort([V || {Label, V} <- persistent_term:get(samples), Label =:= Q]),
    case length(Values) of
        0 -> <<Q/binary, " · no samples"/utf8>>;
        N -> iolist_to_binary([Q, ~" · ", integer_to_binary(N), ~" samples · p95 ",
                integer_to_binary(lists:nth((95 * N + 99) div 100, Values)), ~" ms"])
    end.
