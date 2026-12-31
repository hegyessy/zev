%% One-off measurement, deliberately outside the default test suite.
%% Compile this fixture and the selected session modules with OTP 28, then run:
%% SESSION_MEASUREMENT_OUTPUT=/tmp/session-baseline.json \
%% SESSION_MEASUREMENT_REVISION=<git-sha> \
%% erl -noshell -pa /path/to/selected/ebin -s session_read_measurement run
%% Optional environment: SESSION_MEASUREMENT_OPS (4000), _TRIALS (5),
%% _WARMUP (1000), _TRACE_OPS (1000). Use identical settings for both versions.
%% Every invocation creates its own temporary Mnesia directory and removes it
%% after stopping Mnesia. It never opens a pre-existing store. Trace probes run
%% separately after timing trials; their throughput is not a benchmark result.
-module(session_read_measurement).
-export([run/0]).

run() ->
    try
        Result = measure(),
        Output = os:getenv("SESSION_MEASUREMENT_OUTPUT",
            filename:join(temp_root(), "session-measurement.json")),
        ok = file:write_file(Output, [json:encode(Result), $\n]),
        io:format("SESSION_MEASUREMENT_COMPLETE ~s~n", [Output]),
        halt(0)
    catch Class:Reason:Stack ->
        io:format(standard_error, "~p:~p~n~p~n", [Class, Reason, Stack]),
        halt(1)
    end.

measure() ->
    "28" = erlang:system_info(otp_release),
    Dir = filename:join(temp_root(), "zev-session-measurement-" ++
        os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive]))),
    false = filelib:is_dir(Dir),
    ok = file:make_dir(Dir),
    application:load(mnesia),
    ok = application:set_env(mnesia, dir, Dir),
    %% Avoid log dumps becoming an accidental difference between short trials.
    ok = application:set_env(mnesia, dump_log_write_threshold, 10000000),
    ok = application:set_env(mnesia, dump_log_time_threshold, 3600000),
    Config = #{table => session_measurement, idle_timeout_ms => 3600000,
        absolute_timeout_ms => 7200000, cleanup_interval_ms => 3600000,
        max_sessions => 10000, max_data_bytes => 16384},
    try
        ok = zev_session_mnesia:install(Config),
        seed(Config),
        {ok, Worker} = zev_session_mnesia:start_link(Config),
        Ops = setting("OPS", 4000),
        Trials = setting("TRIALS", 5),
        Warmup = setting("WARMUP", 1000),
        TraceOps = setting("TRACE_OPS", 1000),
        %% Distinct keys within a batch keep the write version cache independent
        %% of client scheduling. The next batch begins after every reply.
        true = lists:all(fun(N) -> N =< 10000 end, [Ops, Warmup, TraceOps]),
        ets:new(session_measurement_versions, [named_table, public, set]),
        erlang:system_flag(scheduler_wall_time, true),
        Environment = environment(Dir),
        Scenarios = [scenario(Worker, Clients, Mode, Ops, Trials, Warmup, TraceOps)
            || Mode <- [read_only, mixed], Clients <- [1, 16, 256]],
        #{schema_version => 1, environment => Environment,
          workload => #{sessions => 10000, request_api => ~"zev_session_mnesia:request/2",
            mixed_write_operation => save, mixed_write_every => 20,
            payload => #{name => ~"Measurement", role => ~"reader"},
            warmup_operations => Warmup, operations_per_trial => Ops,
            trials => Trials, trace_probe_operations => TraceOps,
            concurrency => [1, 16, 256], arrival_model => closed_loop,
            cleanup_interval_ms => 3600000, idle_timeout_ms => 3600000,
            mnesia_dump_log_write_threshold => 10000000},
          scenarios => Scenarios}
    after
        case ets:whereis(session_measurement_versions) of
            undefined -> ok;
            _ -> ets:delete(session_measurement_versions)
        end,
        case whereis(session_measurement) of
            undefined -> ok;
            Pid -> gen_server:stop(Pid)
        end,
        application:stop(mnesia),
        ok = file:del_dir_r(Dir)
    end.

temp_root() ->
    case os:type() of {unix, darwin} -> "/private/tmp"; _ -> "/tmp" end.

setting(Name, Default) ->
    case os:getenv("SESSION_MEASUREMENT_" ++ Name) of
        false -> Default;
        Text -> Value = list_to_integer(Text), true = Value > 0, Value
    end.

seed(#{table := Table} = Config) ->
    Now = erlang:system_time(millisecond),
    {atomic, ok} = mnesia:sync_transaction(fun() ->
        lists:foreach(fun(N) ->
            Key = key(N),
            Row = zev_session_record:new(#{name => ~"Measurement", role => ~"reader"},
                binary:encode_hex(<<1:256>>), Now, Config),
            mnesia:write(Table, {zev_session_row, {session, Key}, Row}, write),
            mnesia:write(Table, {zev_session_row,
                {expiry, maps:get(deadline, Row), Key}, true}, write)
        end, lists:seq(1, 10000)),
        mnesia:write(Table, {zev_session_row, metadata,
            #{count => 10000, high_water => Now}}, write)
    end),
    ok = mnesia:sync_log().

key(N) -> {~"measurement", <<N:256>>}.

scenario(Worker, Clients, Mode, Ops, Trials, Warmup, TraceOps) ->
    io:format("Measuring ~p clients, ~p~n", [Clients, Mode]),
    batch(Worker, Clients, Mode, Warmup),
    Samples = [begin
        Sample = batch(Worker, Clients, Mode, Ops),
        Sample#{trial => N}
    end || N <- lists:seq(1, Trials)],
    Probe = trace_probe(Worker, Clients, Mode, TraceOps),
    Throughputs = lists:sort([maps:get(throughput_ops_s, S) || S <- Samples]),
    #{clients => Clients, mode => Mode, trials => Samples,
      throughput_ops_s => #{median => percentile(Throughputs, 50),
        minimum => hd(Throughputs), maximum => lists:last(Throughputs)},
      trace_probe => Probe}.

batch(Worker, Clients, Mode, Ops) ->
    Parent = self(),
    Ref = make_ref(),
    Children = [begin
        Count = Ops div Clients + case N =< Ops rem Clients of true -> 1; false -> 0 end,
        spawn_monitor(fun() ->
            Parent ! {Ref, ready},
            receive {Ref, go} -> ok end,
            Before = reductions(self()),
            Latencies = requests(Count, N, Clients, Mode, []),
            Parent ! {Ref, done, Latencies, reductions(self()) - Before}
        end)
    end || N <- lists:seq(1, Clients)],
    ready(Ref, Clients),
    WorkerBefore = reductions(Worker),
    SchedulersBefore = erlang:statistics(scheduler_wall_time),
    Start = erlang:monotonic_time(),
    [Pid ! {Ref, go} || {Pid, _} <- Children],
    {Latencies, CallerReductions} = collect(Ref, Clients, [], 0),
    Stop = erlang:monotonic_time(),
    SchedulersAfter = erlang:statistics(scheduler_wall_time),
    WorkerReductions = reductions(Worker) - WorkerBefore,
    [erlang:demonitor(Monitor, [flush]) || {_, Monitor} <- Children],
    Sorted = lists:sort(Latencies),
    ElapsedNs = erlang:convert_time_unit(Stop - Start, native, nanosecond),
    #{operations => Ops, elapsed_ns => ElapsedNs,
      read_operations => Ops - case Mode of mixed -> Ops div 20; _ -> 0 end,
      save_operations => case Mode of mixed -> Ops div 20; _ -> 0 end,
      operations_per_client => #{minimum => Ops div Clients,
        maximum => (Ops + Clients - 1) div Clients},
      throughput_ops_s => Ops * 1000000000 / ElapsedNs,
      latency_us => #{p50 => percentile(Sorted, 50) / 1000,
        p99 => percentile(Sorted, 99) / 1000, maximum => lists:last(Sorted) / 1000},
      scheduler_utilization => scheduler_utilization(SchedulersBefore, SchedulersAfter),
      reductions => #{worker => WorkerReductions, callers => CallerReductions}}.

ready(_, 0) -> ok;
ready(Ref, N) ->
    receive
        {Ref, ready} -> ready(Ref, N - 1);
        {'DOWN', _, process, _, Reason} -> error({client_failed, Reason})
    after 90000 -> error(client_start_timeout)
    end.

collect(_, 0, Latencies, Reductions) -> {lists:append(Latencies), Reductions};
collect(Ref, N, Latencies, Reductions) ->
    receive
        {Ref, done, Values, Used} -> collect(Ref, N - 1, [Values | Latencies], Reductions + Used);
        {'DOWN', _, process, _, normal} -> collect(Ref, N, Latencies, Reductions);
        {'DOWN', _, process, _, Reason} -> error({client_failed, Reason})
    after 90000 -> error(client_completion_timeout)
    end.

requests(0, _, _, _, Acc) -> Acc;
requests(Count, Index, Clients, Mode, Acc) ->
    Key = key(1 + (Index - 1) rem 10000),
    Op = case Mode =:= mixed andalso Index rem 20 =:= 0 of
        true ->
            Version = case ets:lookup(session_measurement_versions, Key) of
                [] -> 1;
                [{_, V}] -> V
            end,
            {save, Key, Version, #{name => ~"Measurement", role => ~"reader",
                write_count => Version}};
        false -> {load, Key}
    end,
    Start = erlang:monotonic_time(),
    {ok, #{version := ActualVersion}} = zev_session_mnesia:request(session_measurement, Op),
    Elapsed = erlang:convert_time_unit(erlang:monotonic_time() - Start, native, nanosecond),
    case Op of
        {save, _, Expected, _} ->
            true = ActualVersion =:= Expected + 1,
            ets:insert(session_measurement_versions, {Key, ActualVersion});
        _ -> true = ActualVersion >= 1
    end,
    requests(Count - 1, Index + Clients, Clients, Mode, [Elapsed | Acc]).

reductions(Pid) -> {reductions, N} = process_info(Pid, reductions), N.

percentile(Sorted, Percent) ->
    lists:nth(max(1, (length(Sorted) * Percent + 99) div 100), Sorted).

scheduler_utilization(Before, After) ->
    {Active, Total} = lists:foldl(fun({Id, A, T}, {AccA, AccT}) ->
        {Id, OldA, OldT} = lists:keyfind(Id, 1, Before),
        {AccA + A - OldA, AccT + T - OldT}
    end, {0, 0}, After),
    case Total of 0 -> 0.0; _ -> Active / Total end.

trace_probe(Worker, Clients, Mode, Ops) ->
    Functions = [{mnesia, sync_log, 0}, {mnesia, write, 3},
        {mnesia, delete, 3}, {mnesia_log, log, 1}, {mnesia_log, slog, 1},
        {disk_log, sync, 1}, {file, sync, 1}],
    %% The production worker marks itself sensitive, which suppresses its
    %% call counts. Temporarily allow tracing only for this separate probe of
    %% fabricated sessions, and restore the production setting afterwards.
    sys:replace_state(Worker, fun(State) -> process_flag(sensitive, false), State end),
    [begin {module, M} = code:ensure_loaded(M),
        1 = erlang:trace_pattern(MFA, true, [call_count])
    end || {M, _, _} = MFA <- Functions],
    try
        batch(Worker, Clients, Mode, Ops),
        Counts = maps:from_list([begin
            {call_count, Count} = erlang:trace_info(MFA, call_count),
            {iolist_to_binary(io_lib:format("~p:~p/~p", tuple_to_list(MFA))), Count}
        end || MFA <- Functions]),
        #{operations => Ops, calls => Counts}
    after
        [erlang:trace_pattern(MFA, false, [call_count]) || MFA <- Functions],
        sys:replace_state(Worker, fun(State) -> process_flag(sensitive, true), State end)
    end.

environment(Dir) ->
    Modules = [zev_session_mnesia, zev_session_mnesia_clock, zev_session_record],
    {ok, OtpVersion} = file:read_file(filename:join([code:root_dir(), "releases",
        erlang:system_info(otp_release), "OTP_VERSION"])),
    DiskCommand = case os:type() of
        {unix, darwin} -> "diskutil info /System/Volumes/Data";
        {unix, linux} -> "lsblk -o NAME,TYPE,FSTYPE,SIZE,ROTA,MOUNTPOINTS";
        _ -> "uname -a"
    end,
    #{revision => unicode:characters_to_binary(os:getenv("SESSION_MEASUREMENT_REVISION", "unspecified")),
      captured_at_utc => list_to_binary(calendar:system_time_to_rfc3339(
        erlang:system_time(second), [{unit, second}, {offset, "Z"}])),
      otp_release => list_to_binary(erlang:system_info(otp_release)),
      otp_version => string:trim(OtpVersion),
      runtime => list_to_binary(erlang:system_info(system_version)),
      architecture => list_to_binary(erlang:system_info(system_architecture)),
      schedulers => erlang:system_info(schedulers),
      schedulers_online => erlang:system_info(schedulers_online),
      logical_processors_available => erlang:system_info(logical_processors_available),
      os => unicode:characters_to_binary(string:trim(os:cmd("uname -a"))),
      disk_filesystem => unicode:characters_to_binary(string:trim(os:cmd("df -k " ++ Dir))),
      disk_inventory => unicode:characters_to_binary(string:trim(os:cmd(DiskCommand))),
      storage_location => list_to_binary(Dir),
      storage_claim => ~"Local filesystem only; not a hosted capacity measurement",
      module_md5 => maps:from_list([{M, binary:encode_hex(M:module_info(md5))} || M <- Modules])}.
