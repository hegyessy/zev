%% One supervised authority per table. Mnesia transactions keep session rows,
%% expiry entries, the capacity count and clock watermark consistent on crash.
-module(zev_session_mnesia).
-moduledoc """
Durable single-node `zev_session_store`.

Configure persistent `mnesia.dir` and stable Erlang node identity. Run `install/1`
before supervising `child_spec/1`; startup checks but never creates/migrates
storage. Select `{zev_session_mnesia, Table}` in middleware. Table is also the
local server name, enforcing one authority. Multi-node schemas and replicated
tables are rejected.

Acknowledgement follows synchronous transaction and local log sync; loads may
persist cleanup/clock watermark. Timeouts/failures may follow commit: never replay
automatically. Local durability assumes filesystem/storage honor synchronization;
no replication, encryption, backup or guarantee against storage loss.

Expiry survives restart; downtime counts with a trustworthy host clock. Startup
rejects clocks behind the persisted watermark: correct time before retrying.
Runtime uses monotonic elapsed time and a nondecreasing watermark; forward jumps
can expire sessions early. If corrected time still trails the watermark, wait
until it catches up or retire the table and install a fresh table with a new
name. Stop all old users and point the worker and middleware to the new table.
This signs everyone out. Never reset metadata or reuse the old table.
Startup cannot detect every downtime clock error.
Restoring old storage cannot reveal later revocations: invalidate credentials
with a fresh table/namespace.

Changed limits do not rewrite rows: save/touch adopt new idle timeout, retain
original absolute deadline; new/renewed sessions use both new timeouts. Reduced
capacity blocks creation without eviction; reduced size limits constrain future
writes.

Positive-integer defaults: `idle_timeout_ms => 1800000` (30 minutes),
`absolute_timeout_ms => 28800000` (8 hours), `max_sessions => 10000`,
`max_data_bytes => 16384`, `cleanup_interval_ms => 1000`. Data size uses Erlang
external term size, not string bytes alone. Cleanup is bounded; every access
checks expiry. Touch never extends absolute lifetime.
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-behaviour(zev_session_store).
-export([install/1, child_spec/1, start_link/1, request/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).
-define(MAX_LOAD_BATCH, 128).

-doc """
Creates/verifies local disk table/metadata. Requires trusted atom `table`
(excluding `undefined`/`schema`); limits/defaults are in the module overview.
Load writable persistent `mnesia.dir` first. Loads configuration, starts required
applications/Mnesia, ensures disk schema, and syncs the log. Compatible reruns
preserve sessions/time metadata; no migration or live backup.

Returns `ok`. Invalid settings raise `{invalid_option, session_mnesia, Key, Reason}`;
missing directory raises `{session_store_setup, directory_required}`;
Storage failures raise `{session_store_setup, Table, Stage}` identifying the
failed operation without including paths or storage contents.
""".
-spec install(map()) -> ok.
install(Options) ->
    #{table := Table} = config(Options),
    %% Loading applies boot-time sys.config before inspecting mnesia.dir.
    %% It does not start Mnesia or create its default directory.
    case application:load(mnesia) of
        ok -> ok;
        {error, {already_loaded, mnesia}} -> ok;
        _ -> error({session_store_setup, mnesia_application_unavailable}, [])
    end,
    Directory = case application:get_env(mnesia, dir) of
        {ok, Dir} -> Dir;
        undefined -> error({session_store_setup, directory_required}, [])
    end,
    setup(Table, directory_unavailable, fun() ->
        ok = filelib:ensure_dir(filename:join(Directory, "schema.DAT"))
    end),
    setup(Table, application_start_failed, fun() ->
        {ok, _} = application:ensure_all_started(zev_session_mnesia),
        {ok, _} = application:ensure_all_started(mnesia)
    end),
    setup(Table, local_disk_schema_required, fun() ->
        ok = mnesia:wait_for_tables([schema], 10000),
        true = mnesia:system_info(db_nodes) =:= [node()],
        case mnesia:table_info(schema, storage_type) of
            ram_copies -> {atomic, ok} = mnesia:change_table_copy_type(schema, node(), disc_copies);
            disc_copies -> ok
        end
    end),
    setup(Table, table_creation_failed, fun() ->
        case mnesia:create_table(Table, [{record_name, zev_session_row},
            {attributes, [key, value]}, {type, ordered_set}, {disc_copies, [node()]},
            {user_properties, [{zev_session_schema, 1}]}]) of
            {atomic, ok} -> ok;
            {aborted, {already_exists, Table}} -> ok;
            _ -> error(setup_failed)
        end
    end),
    case ready(Table) of
        ok -> ok;
        {error, Reason} -> error({session_store_setup, Table, Reason}, [])
    end,
    setup(Table, metadata_initialization_failed, fun() ->
        %% Safe to rerun installation: never reset existing sessions or time.
        {atomic, ok} = mnesia:sync_transaction(fun() ->
            case mnesia:read(Table, metadata, write) of
                [] ->
                    0 = mnesia:table_info(Table, size),
                    write(Table, metadata, #{count => 0, high_water => 0});
                [_] -> ok
            end
        end, [], 5)
    end),
    setup(Table, log_sync_failed, fun() -> ok = mnesia:sync_log() end).

setup(Table, Stage, Run) ->
    try Run(), ok
    catch _:_ -> error({session_store_setup, Table, Stage}, []) end.

-doc """
Validates table/limits; returns a child specification with ID
`{zev_session_mnesia, Table}`. Requires completed installation and Mnesia startup;
see `install/1`.
""".
-spec child_spec(map()) -> supervisor:child_spec().
child_spec(Options) ->
    #{table := Table} = config(Options),
    #{id => {?MODULE, Table}, start => {?MODULE, start_link, [Options]}}.

-doc """
Starts/links the authority registered as local `Table`, using `install/1`
options; returns the standard `gen_server:start_link` result. Missing/incompatible
table, missing metadata or clock rollback stops startup with
`session_store_not_ready`, `session_store_metadata_missing` or
`session_store_clock_behind`. When Mnesia is stopped the readiness reason is
`mnesia_not_running`. Does not install storage.
""".
-spec start_link(map()) -> gen_server:start_ret().
start_link(Options) ->
    #{table := Table} = Config = config(Options),
    %% The trusted table atom is also the local worker name. A second authority
    %% cannot accidentally use different expiry or capacity settings.
    gen_server:start_link({local, Table}, ?MODULE, Config, []).

config(Options) ->
    Defaults = #{idle_timeout_ms => 1800000, absolute_timeout_ms => 28800000,
        max_sessions => 10000, max_data_bytes => 16384, cleanup_interval_ms => 1000},
    zev_options:allowed(Options, [table | maps:keys(Defaults)], session_mnesia),
    Table = zev_options:required(Options, table, session_mnesia),
    zev_options:require(is_atom(Table) andalso Table =/= undefined andalso Table =/= schema,
        session_mnesia, table, expected_table_atom),
    Config = maps:merge(Defaults, Options),
    maps:foreach(fun(Key, _) ->
        N = maps:get(Key, Config),
        zev_options:require(is_integer(N) andalso N > 0, session_mnesia, Key, expected_positive_integer)
    end, Defaults),
    Config.

-doc """
Executes `zev_session_store:operation/0` against table server/PID; returns the
store-contract result. A five-second deadline rejects expired queued requests;
exit/timeout returns `{error, unavailable}`. Atomic checks/expiry sampling follow
table locking; acknowledgement follows log sync. Timeout may follow commit;
never replay automatically.
""".
-spec request(gen_server:server_ref(), zev_session_store:operation()) -> zev_session_store:reply().
request(Server, Operation) ->
    Deadline = erlang:monotonic_time(millisecond) + 5000,
    try gen_server:call(Server, {request, Deadline, Operation}, 5000)
    catch exit:_ -> {error, unavailable} end.

-doc false.
init(#{table := Table} = Config) ->
    process_flag(sensitive, true),
    case ready(Table) of
        ok ->
            case mnesia:transaction(fun() -> metadata(Table, read) end, [], 5) of
                {atomic, #{high_water := HighWater}} ->
                    {Wall, Mono} = clock_sample(),
                    case zev_session_mnesia_clock:start(Wall, Mono, HighWater) of
                        {ok, Clock} ->
                            schedule(Config),
                            {ok, Config#{clock => Clock, loads => [],
                                load_count => 0, load_flush => undefined}};
                        {error, clock_behind} -> {stop, {session_store_clock_behind, Table}}
                    end;
                _ -> {stop, {session_store_metadata_missing, Table, run_install}}
            end;
        {error, Reason} -> {stop, {session_store_not_ready, Table, Reason}}
    end.

ready(Table) ->
    case mnesia:system_info(is_running) of
        yes -> check_table(Table);
        _ -> {error, mnesia_not_running}
    end.

check_table(Table) ->
    try
        case mnesia:wait_for_tables([Table], 1000) of
            ok ->
                [Local] = mnesia:system_info(db_nodes),
                true = Local =:= node(),
                [Local] = mnesia:table_info(Table, disc_copies),
                [] = mnesia:table_info(Table, ram_copies),
                [] = mnesia:table_info(Table, disc_only_copies),
                ordered_set = mnesia:table_info(Table, type),
                zev_session_row = mnesia:table_info(Table, record_name),
                [key, value] = mnesia:table_info(Table, attributes),
                1 = proplists:get_value(zev_session_schema, mnesia:table_info(Table, user_properties)),
                ok;
            _ -> {error, table_unavailable_run_install}
        end
    catch _:_ -> {error, incompatible_table_or_nonlocal_schema} end.

-doc false.
handle_call({request, Deadline, {load, Key}}, From, State) ->
    {noreply, queue_load({From, Deadline, Key}, State)};
handle_call({request, Deadline, Operation}, _, State0) ->
    State = flush_loads(State0),
    {Reply, Next} = transact(fun(Current) -> operate(Operation, Current) end, Deadline, State),
    {reply, Reply, Next};
handle_call(_, _, State) -> {reply, {error, invalid}, flush_loads(State)}.
-doc false.
handle_cast(_, State) -> {noreply, flush_loads(State)}.
-doc false.
handle_info({flush_loads, Ref}, #{load_flush := Ref} = State) ->
    {noreply, flush_loads(State)};
handle_info({flush_loads, _}, State) -> {noreply, State};
handle_info(cleanup, State0) ->
    State = flush_loads(State0),
    {_, Next} = transact(fun(Current) -> operate(cleanup, Current) end,
        erlang:monotonic_time(millisecond) + 5000, State),
    schedule(Next),
    {noreply, Next};
handle_info(_, State) -> {noreply, flush_loads(State)}.
-doc false.
format_status(Status) -> maps:map(fun(_, _) -> redacted end, Status).
schedule(#{cleanup_interval_ms := Interval}) -> erlang:send_after(Interval, self(), cleanup).

%% A message at the end of the current mailbox collects already queued loads,
%% without a timer or taking calls out of order. Mutations flush them first.
queue_load(Load, #{loads := Loads, load_count := Count} = State0) ->
    State = case Count of
        0 -> Ref = make_ref(), self() ! {flush_loads, Ref}, State0#{load_flush => Ref};
        _ -> State0
    end,
    Next = State#{loads => [Load | Loads], load_count => Count + 1},
    case Count + 1 of
        ?MAX_LOAD_BATCH -> flush_loads(Next);
        _ -> Next
    end.

flush_loads(#{loads := []} = State) -> State;
flush_loads(#{loads := Reversed} = State) ->
    Loads = lists:reverse(Reversed),
    Requests = [{Deadline, Key} || {_, Deadline, Key} <- Loads],
    Deadline = lists:max([Until || {Until, _} <- Requests]),
    Cleared = State#{loads => [], load_count => 0, load_flush => undefined},
    {Result, Next} = transact(fun(Current) -> load_batch(Requests, Current) end, Deadline, Cleared),
    Replies = case Result of
        Values when is_list(Values) -> Values;
        Error -> lists:duplicate(length(Loads), Error)
    end,
    [gen_server:reply(From, Reply) || {{From, _, _}, Reply} <- lists:zip(Loads, Replies)],
    Next.

transact(Operation, Deadline, #{table := Table, clock := Clock} = State) ->
    try mnesia:sync_transaction(fun() ->
        %% Acquire all session-table locks before sampling expiry. A checkpoint
        %% or another transaction holding a row must not make that sample stale.
        mnesia:write_lock_table(Table),
        Meta = metadata(Table, write),
        {Now, Mono} = advance(Clock, maps:get(high_water, Meta), Deadline),
        Clean = cleanup(128, State#{now => Now, count => maps:get(count, Meta)}),
        %% Cleanup work must not consume a session's remaining lifetime and then
        %% allow a save/touch to extend an already expired record.
        {CommitTime, _} = NextClock = advance({Now, Mono}, Now, Deadline),
        {Reply, Next} = Operation(Clean#{now => CommitTime}),
        write(Table, metadata, #{count => maps:get(count, Next), high_water => CommitTime}),
        {Reply, NextClock}
    end, [], 5) of
        {atomic, {Reply, NextClock}} ->
            NextState = State#{clock => NextClock},
            %% A transaction commit alone is not our acknowledgement boundary.
            %% Even conflict/not_found can have removed expired rows.
            Synced = try mnesia:sync_log() catch _:_ -> unavailable end,
            case Synced of
                ok -> {Reply, NextState};
                _ -> {{error, unavailable}, NextState}
            end;
        {aborted, _} -> {{error, unavailable}, State}
    catch _:_ -> {{error, unavailable}, State} end.

clock_sample() ->
    Mono = erlang:monotonic_time(millisecond),
    %% Derive both readings from the same sample; separate rounded wall/mono
    %% calls can introduce artificial drift when repeatedly re-anchored.
    {Mono + erlang:time_offset(millisecond), Mono}.
advance(Clock, HighWater, Deadline) ->
    {Wall, Mono} = clock_sample(),
    case Mono < Deadline of true -> ok; false -> mnesia:abort(deadline) end,
    {Now, _} = zev_session_mnesia_clock:advance(Clock, Wall, Mono),
    {max(Now, HighWater), Mono}.

metadata(Table, Lock) ->
    [{zev_session_row, metadata, #{count := Count, high_water := Time} = Meta}] =
        mnesia:read(Table, metadata, Lock),
    true = is_integer(Count) andalso Count >= 0 andalso is_integer(Time) andalso Time >= 0,
    Meta.
write(Table, Key, Value) -> mnesia:write(Table, {zev_session_row, Key, Value}, write).

load_batch(Requests, State) ->
    %% Requests share the post-lock, post-cleanup expiry sample. An expired
    %% caller must not abort other requests whose entry deadlines still hold.
    lists:mapfoldl(fun({Deadline, Key}, Current) ->
        case erlang:monotonic_time(millisecond) < Deadline of
            true -> operate({load, Key}, Current);
            false -> {{error, unavailable}, Current}
        end
    end, State, Requests).

operate(cleanup, State) -> {ok, State};
operate({create, Key, Data, Csrf}, State) ->
    case zev_session_record:valid_new(Key, Data, Csrf, State) of
        ok ->
            case live(Key, State) of
                {ok, _, Next} -> {{error, conflict}, Next};
                {not_found, #{count := Count, max_sessions := Max} = Next} when Count >= Max ->
                    {{error, full}, Next};
                {not_found, Next} -> insert(Key, zev_session_record:new(Data, Csrf, maps:get(now, Next), Next), Next)
            end;
        Error -> {Error, State}
    end;
operate({load, Key}, State) ->
    case live(Key, State) of
        {ok, Row, Next} -> {{ok, zev_session_record:snapshot(Row)}, Next};
        {not_found, Next} -> {not_found, Next}
    end;
operate({revoke, Key}, State) ->
    case live(Key, State) of
        {ok, Row, Next} -> {ok, remove(Key, Row, Next)};
        {not_found, Next} -> {{error, conflict}, Next}
    end;
operate({touch, Key, Version}, State) ->
    case live(Key, State) of
        {ok, #{version := Version} = Row, Next} ->
            insert(Key, zev_session_record:touch(Row, maps:get(now, Next), Next), remove(Key, Row, Next));
        %% The save that moved the version already extended this live session.
        {ok, Row, Next} -> {{ok, zev_session_record:snapshot(Row)}, Next};
        {not_found, Next} -> {{error, conflict}, Next}
    end;
operate({save, Key, Version, Data}, State) ->
    case zev_session_record:valid_data(Data, State) of
        ok -> change(Key, Version, State, fun(Row, S) ->
            insert(Key, zev_session_record:save(Row, Data, maps:get(now, S), S), remove(Key, Row, S)) end);
        Error -> {Error, State}
    end;
operate({renew, Key, Version, NewKey, Data, Csrf}, State) ->
    case zev_session_record:valid_new(NewKey, Data, Csrf, State) of
        ok -> change(Key, Version, State, fun(Row, S) ->
            case live(NewKey, S) of
                {ok, _, Next} -> {{error, conflict}, Next};
                {not_found, Next} -> insert(NewKey, zev_session_record:new(Data, Csrf, maps:get(now, Next), Next), remove(Key, Row, Next))
            end
        end);
        Error -> {Error, State}
    end;
operate(_, State) -> {{error, invalid}, State}.

change(Key, Version, State, Fun) ->
    case live(Key, State) of
        {ok, #{version := Version} = Row, Next} -> Fun(Row, Next);
        {ok, _, Next} -> {{error, conflict}, Next};
        {not_found, Next} -> {{error, conflict}, Next}
    end.
live(Key, #{table := Table, now := Now} = State) ->
    case mnesia:read(Table, {session, Key}, write) of
        [{zev_session_row, _, #{deadline := Deadline} = Row}] when Now < Deadline -> {ok, Row, State};
        [{zev_session_row, _, Row}] -> {not_found, remove(Key, Row, State)};
        [] -> {not_found, State}
    end.
insert(Key, #{deadline := Deadline} = Row, #{table := Table, count := Count} = State) ->
    write(Table, {session, Key}, Row),
    write(Table, {expiry, Deadline, Key}, true),
    {{ok, zev_session_record:snapshot(Row)}, State#{count => Count + 1}}.
remove(Key, #{deadline := Deadline}, #{table := Table, count := Count} = State) ->
    mnesia:delete(Table, {session, Key}, write),
    mnesia:delete(Table, {expiry, Deadline, Key}, write),
    State#{count => Count - 1}.
cleanup(0, State) -> State;
cleanup(Budget, #{table := Table, now := Now} = State) ->
    case mnesia:next(Table, {expiry, -1, 0}) of
        {expiry, Deadline, Key} when Deadline =< Now ->
            [{zev_session_row, _, Row}] = mnesia:read(Table, {session, Key}, write),
            cleanup(Budget - 1, remove(Key, Row, State));
        _ -> State
    end.
