%% Runs in disposable, separate VMs. The test driver terminates the writer
%% only after ACK, then verifies the disk state in a new VM.
-module(durable_session_lifecycle).
-export([seed/0, verify/0]).

seed() ->
    [begin
        ok = zev_session_mnesia:install(Config),
        {ok, _} = zev_session_mnesia:start_link(Config)
    end || Config <- configs()],
    [new(lifecycle_sessions, N) || N <- [1, 2, 4, 5]],
    {ok, #{version := 2}} = call(lifecycle_sessions, {save, key(1), 1, #{name => <<"Ada">>}}),
    {ok, #{version := 1}} = call(lifecycle_sessions,
        {renew, key(2), 1, key(3), #{name => <<"Renewed">>}, token(2)}),
    ok = call(lifecycle_sessions, {revoke, key(4)}),
    {ok, #{version := 1}} = call(lifecycle_sessions, {touch, key(5), 1}),
    [new(idle_sessions, N) || N <- lists:seq(1, 4)],
    new(absolute_sessions, 1),
    timer:sleep(100),
    {ok, _} = call(absolute_sessions, {touch, key(1), 1}),
    acknowledge_read_clock(),
    io:format("~nDURABLE_ACK~n"),
    timer:sleep(infinity).

verify() ->
    [begin {ok, _} = zev_session_mnesia:start_link(Config) end || Config <- configs()],
    {ok, #{version := 2, data := #{name := <<"Ada">>}, csrf := Token1}} =
        call(lifecycle_sessions, {load, key(1)}),
    Token1 = token(1),
    {ok, #{version := 1, data := #{name := <<"Renewed">>}, csrf := Token2}} =
        call(lifecycle_sessions, {load, key(3)}),
    Token2 = token(2),
    {ok, #{version := 1}} = call(lifecycle_sessions, {load, key(5)}),
    [begin
        not_found = call(lifecycle_sessions, {load, key(N)}),
        {error, conflict} = call(lifecycle_sessions, {save, key(N), 1, #{resurrected => true}}),
        {error, conflict} = call(lifecycle_sessions, {touch, key(N), 1}),
        {error, conflict} = call(lifecycle_sessions, {renew, key(N), 1, key(99), #{}, token(1)})
    end || N <- [2, 4]],
    not_found = call(lifecycle_sessions, {load, key(99)}),
    not_found = call(idle_sessions, {load, key(1)}),
    {error, conflict} = call(idle_sessions, {touch, key(2), 1}),
    {error, conflict} = call(idle_sessions, {save, key(3), 1, #{}}),
    {error, conflict} = call(idle_sessions, {renew, key(4), 1, key(99), #{}, token(1)}),
    not_found = call(absolute_sessions, {load, key(1)}),
    verify_read_clock(),
    io:format("~nDURABLE_VERIFIED~n"),
    halt(0).

acknowledge_read_clock() ->
    %% This table keeps the default long lifetime: advancing its worker clock
    %% must leave the row live. Only the acknowledged loads persist that time.
    Config = read_clock_config(),
    ok = zev_session_mnesia:install(Config),
    {ok, Worker} = zev_session_mnesia:start_link(Config),
    new(read_clock_sessions, 1),
    ok = sys:suspend(Worker),
    _ = sys:replace_state(Worker, fun(#{clock := {Previous, _}} = State) ->
        Mono = erlang:monotonic_time(millisecond),
        Wall = Mono + erlang:time_offset(millisecond),
        State#{clock => {max(Wall, Previous) + 60000, Mono}}
    end),
    %% Queue a bounded burst before resuming so the grouped load path runs.
    %% Use the existing gen_server protocol to avoid caller scheduling races.
    Deadline = erlang:monotonic_time(millisecond) + 5000,
    Refs = [begin
        Ref = make_ref(),
        Worker ! {'$gen_call', {self(), Ref}, {request, Deadline, {load, key(1)}}},
        Ref
    end || _ <- lists:seq(1, 16)],
    ok = sys:resume(Worker),
    [receive
        {Ref, {ok, #{version := 1}}} -> ok;
        {Ref, Other} -> error({read_clock_load_failed, Other})
    after 5000 -> error(read_clock_load_timeout)
    end || Ref <- Refs],
    ok.

verify_read_clock() ->
    %% A new VM sees the unchanged host clock behind the acknowledged reads.
    %% Isolate the expected start_link failure from the verifier's own links.
    Parent = self(),
    Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        process_flag(trap_exit, true),
        Parent ! {Ref, zev_session_mnesia:start_link(read_clock_config())}
    end),
    Result = receive {Ref, Reply} -> Reply
        after 5000 -> error(read_clock_start_timeout) end,
    {error, {session_store_clock_behind, read_clock_sessions}} = Result,
    receive {'DOWN', Monitor, process, Pid, normal} -> ok
        after 5000 -> error(read_clock_helper_timeout) end.

%% Deliberately excluded from configs(): restarting this table must fail.
read_clock_config() -> #{table => read_clock_sessions, cleanup_interval_ms => 60000}.

configs() -> [
    #{table => lifecycle_sessions, cleanup_interval_ms => 60000},
    #{table => idle_sessions, idle_timeout_ms => 500, cleanup_interval_ms => 60000},
    #{table => absolute_sessions, idle_timeout_ms => 60000, absolute_timeout_ms => 1000,
      cleanup_interval_ms => 60000}].
key(N) -> {<<"crash-test">>, crypto:hash(sha256, integer_to_binary(N))}.
token(N) -> binary:encode_hex(<<N:256>>).
call(Table, Op) -> zev_session_mnesia:request(Table, Op).
new(Table, N) -> {ok, _} = call(Table, {create, key(N), #{}, token(1)}).
