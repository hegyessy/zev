%% Common OTP plumbing in both arms. Only the guard traps exits.
-module(read_guard).
-moduledoc false.
-export([start/2, cancel/1, outcome/1]).

%% Only the instrumented lab build records guard pids.
-ifdef(LAB).
-define(TRACK(Job), reads_data:track(Job)).
-else.
-define(TRACK(Job), Job).
-endif.

start(Fun, Deadline) ->
    Owner = self(),
    Job = spawn_monitor(fun() ->
        process_flag(sensitive, true),
        process_flag(trap_exit, true),
        Watch = monitor(process, Owner),
        Guard = self(),
        Tag = make_ref(),
        Heap = #{size => 500000, include_shared_binaries => true, kill => true, error_logger => false},
        Left = Deadline - now_ms(),
        if Left =< 0 -> exit({read, timeout}); true -> ok end,
        {Worker, Ref} = spawn_opt(fun() ->
            process_flag(sensitive, true),
            Guard ! {Tag, run(Fun)}
        end, [link, monitor, {max_heap_size, Heap}]),
        Result = receive
            {Tag, Value} -> Value;
            {'EXIT', Worker, _} -> failed;
            {'DOWN', Watch, process, Owner, _} -> cancelled;
            cancel -> cancelled
        after max(0, Deadline - now_ms()) -> timeout
        end,
        exit(Worker, kill),
        receive {'DOWN', Ref, process, Worker, _} -> ok end,
        case now_ms() >= Deadline of
            true -> exit({read, timeout});
            false -> exit({read, Result})
        end
    end),
    ?TRACK(Job).

cancel({Pid, _}) -> Pid ! cancel, ok.

outcome({read, Result}) -> Result;
outcome(_) -> failed.

now_ms() -> erlang:monotonic_time(millisecond).

run(Fun) ->
    try
        Value = Fun(),
        case erlang:external_size(Value) =< 16384 of
            true when is_binary(Value) -> {ok, binary:copy(Value)};
            true -> {ok, Value};
            false -> too_large
        end
    catch _:_ -> failed end.
