%% Diagnostic runs only. Compare caller entry to owner callback entry and
%% sample publication wall times in an isolated local trace session.
-module(timing_probe).
-moduledoc false.
-export([start/1, finish/0, renders/0]).

start(Live) ->
    Collector = spawn_link(fun() -> gather([]) end),
    true = register(channel_timing, Collector),
    T = trace:session_create(channel_trace, Collector, []),
    %% Live workers deliberately suppress tracing. Restrict Live diagnostics
    %% to the board publisher. In the headless game, time the owner handoff.
    case Live of
        true -> 1 = trace:function(T, {zev_events,publish,1}, [{'_',[],[{return_trace}]}], [local]);
        false ->
            1 = trace:function(T, {world_map,move,1}, [{'_',[],[{return_trace}]}], [local]),
            1 = trace:function(T, {world_map,handle_call,3},
                [{[{move,'_'},{'$1','_'},'_'],[],[{message,'$1'}]}], [local])
    end,
    trace:process(T, all, true, [call, arity, monotonic_timestamp]),
    put(channel_session, T),
    #{ok => true}.

finish() ->
    T = erase(channel_session),
    Ref = trace:delivered(T, all),
    receive {trace_delivered, all, Ref} -> ok after 5000 -> error(delivery) end,
    trace:session_destroy(T),
    channel_timing ! {done, self()},
    receive {samples, Summary} -> Summary end.

%% Trace messages from different senders can arrive out of order.
%% Keep only metadata, sort by timestamp before pairing the two processes.
gather(Events) ->
    receive
        {trace_ts, P, call, {M,_,_}, At} ->
            gather([{At,1,P,M,call}|Events]);
        {trace_ts, _, call, {M,handle_call,3}, P, At} ->
            gather([{At,2,P,M,owner}|Events]);
        {trace_ts, P, return_from, {M,F,_}, _, At} ->
            gather([{At,3,P,M,F}|Events]);
        {done, From} ->
            {Pending, Acc} = lists:foldl(fun pair/2, {#{},#{}}, lists:sort(Events)),
            From ! {samples, (maps:map(fun(_, Times) -> summary(lists:sort(Times)) end,
                maps:remove(unpaired,Acc)))#{incomplete => map_size(Pending) + maps:get(unpaired,Acc,0)}}
    end.

pair({At,1,P,M,_}, {Starts,Acc}) -> {Starts#{{P,M} => At}, Acc};
pair({At,2,P,M,_}, {Starts,Acc}) ->
    Key = move_to_owner,
    case maps:find({P,M}, Starts) of
        error -> {Starts,unpaired(Acc)};
        {ok, Start} -> {Starts,add(Key, At, Start, Acc)}
    end;
pair({At,3,P,M,F}, {Starts,Acc}) ->
    Key = F,
    case maps:take({P,M}, Starts) of
        error -> {Starts,unpaired(Acc)};
        {Start, Next} -> {Next, add(Key, At, Start, Acc)}
    end.

unpaired(Acc) -> Acc#{unpaired => maps:get(unpaired,Acc,0)+1}.

add(Key, At, Start, Acc) ->
    Elapsed = erlang:convert_time_unit(At-Start,native,microsecond),
    Acc#{Key => [Elapsed | maps:get(Key, Acc, [])]}.

summary(Times) ->
    N = length(Times),
    #{samples => N, p50_us => lists:nth(ceil(N*0.50),Times),
      p95_us => lists:nth(ceil(N*0.95),Times), p99_us => lists:nth(ceil(N*0.99),Times)}.

%% Time public example renderers on throwaway state outside sensitive workers.
renders() ->
    View = board_store:read(),
    Board = fun(Role) -> fun() ->
        board:render(#{view => View, role => Role, created => 0, notice => <<>>})
    end end,
    Fleet = {1, 0, 3, 3, {99, 96, #{{3,3} => 96}}},
    #{reader => measure(Board(reader)), editor => measure(Board(editor)),
      world => measure(fun() -> world:render({none, Fleet, #{0 => true}}) end)}.

measure(Fun) ->
    Bytes = iolist_size(Fun()),
    Times = [begin
        Start = erlang:monotonic_time(microsecond),
        Bytes = iolist_size(Fun()),
        erlang:monotonic_time(microsecond) - Start
    end || _ <- lists:seq(1,2000)],
    (summary(lists:sort(Times)))#{bytes => Bytes}.
