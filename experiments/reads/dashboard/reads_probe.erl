%% All viewers share one sample per second. Monitor only this demo's
%% connected components. No user process identifiers cross the HTTP boundary.
-module(reads_probe).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/0, init/1, handle_cast/2, handle_call/3, handle_info/2]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
init([]) -> {ok, #{owners => #{}}}.

handle_cast({watch, Pid, Kind}, #{owners := Owners} = S) ->
    monitor(process, Pid),
    {noreply, S#{owners := Owners#{Pid => Kind}}}.

handle_info({'DOWN', _, process, Pid, _}, #{owners := Owners} = S) ->
    {noreply, S#{owners := maps:remove(Pid, Owners)}};
handle_info({timeout, Ref, detach}, #{timer := Ref, owners := Owners}) ->
    ok = zev_metrics:detach(),
    {noreply, #{owners => Owners}};
handle_info(_, S) -> {noreply, S}.

handle_call(sample, _, S) ->
    Now = erlang:monotonic_time(millisecond),
    case S of
        #{at := Last, sample := Cached} when Now - Last < 1000 ->
            {reply, Cached, S};
        #{timer := Ref} ->
            erlang:cancel_timer(Ref),
            sample(Now, S);
        _ ->
            case zev_metrics:attach() of
                ok -> sample(Now, S);
                {error, already_attached} -> {reply, occupied, S}
            end
    end;
%% Only the terminal can inject work. Two independent counts let the
%% browser check a slow render and the rate of actual publish calls.
handle_call(burst, _, #{owners := Owners} = S) ->
    Pids = [P || P := ~"report" <- Owners],
    [begin
        P ! slow_render,
        [P ! demo_message || _ <- lists:seq(1, 32)]
    end || P <- Pids],
    [ok = zev_events:publish(read_access) || _ <- lists:seq(1, 100)],
    {reply, #{reports => length(Pids), queued_each => 32, publications => 100}, S}.

sample(Now, #{owners := Owners} = S) ->
    #{publications := Count, render_us := #{total := Us, count := Renders}} = zev_metrics:snapshot(),
    Streams = proplists:get_value(active, supervisor:count_children(zev_live_workers)),
    Rows = maps:from_list([{K, region(K, Owners)} || K <- [~"search", ~"report"]]),
    Delta = case S of
        #{at := Last, count := C, renders := R, us := U} ->
            #{window => Now - Last, published => Count - C, renders => Renders - R, us => Us - U};
        _ -> #{}
    end,
    Sample = Delta#{regions => Rows, streams => Streams},
    {reply, Sample, #{owners => Owners, timer => erlang:start_timer(3000, self(), detach),
        sample => Sample, at => Now, count => Count, renders => Renders, us => Us}}.

region(Kind, Owners) ->
    lists:foldl(fun
        ([{memory, Bytes}, {message_queue_len, N}], #{count := C, bytes := B, queue := Q}) ->
            #{count => C + 1, bytes => B + Bytes, queue => Q + N};
        (undefined, Acc) -> Acc
    end, #{count => 0, bytes => 0, queue => 0},
        [process_info(Pid, [memory, message_queue_len]) || Pid := K <- Owners, K =:= Kind]).
