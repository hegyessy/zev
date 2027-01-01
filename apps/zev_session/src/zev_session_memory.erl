%% One serialized authority per store. No public ETS table or raw cookie IDs.
-module(zev_session_memory).
-moduledoc """
Supervised in-memory `zev_session_store`: one server serializes/owns all rows;
restart loses all sessions. Supervise `child_spec/1`; select
`{zev_session_memory, ServerNameOrPid}` in middleware. No public ETS, persistence
or replication.

Positive-integer defaults: `idle_timeout_ms => 1800000` (30 minutes),
`absolute_timeout_ms => 28800000` (8 hours), `max_sessions => 10000`,
`max_data_bytes => 16384`, `cleanup_interval_ms => 1000`. Data size uses Erlang
external term size, not string bytes alone. Cleanup is bounded; every access
checks expiry. Touch never extends absolute lifetime.
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-behaviour(zev_session_store).
-export([start_link/1, child_spec/1, request/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).

-doc """
Validates options and returns a supervisor child specification. Optional `name`
is an atom or `{via, Module, Name}`, used for registration and child ID; unnamed
children use ID `zev_session_memory`. Limits/defaults are in the module overview.
Unknown/invalid settings raise `{invalid_option, session_memory, Key, Reason}`.
""".
-spec child_spec(map()) -> supervisor:child_spec().
child_spec(Options) ->
    _ = config(Options),
    #{id => maps:get(name, Options, ?MODULE), start => {?MODULE, start_link, [Options]}}.

-doc """
Starts/links an empty server, optionally registered by `name`. Uses `child_spec/1` options; returns the standard `gen_server:start_link` result.
""".
-spec start_link(map()) -> gen_server:start_ret().
start_link(Options) ->
    Config = config(Options),
    case maps:find(name, Options) of
        {ok, Name} when is_atom(Name) -> gen_server:start_link({local, Name}, ?MODULE, Config, []);
        {ok, {via, _, _} = Name} -> gen_server:start_link(Name, ?MODULE, Config, []);
        error -> gen_server:start_link(?MODULE, Config, [])
    end.

config(Options) ->
    Defaults = #{idle_timeout_ms => 1800000, absolute_timeout_ms => 28800000,
        max_sessions => 10000, max_data_bytes => 16384, cleanup_interval_ms => 1000},
    zev_options:allowed(Options, [name | maps:keys(Defaults)], session_memory),
    case maps:find(name, Options) of
        error -> ok;
        {ok, Name} when is_atom(Name) -> ok;
        {ok, {via, Module, _}} when is_atom(Module) -> ok;
        _ -> error({invalid_option, session_memory, name, expected_atom_or_via}, [])
    end,
    Config = maps:merge(Defaults, maps:remove(name, Options)),
    maps:foreach(fun(Key, N) -> zev_options:require(is_integer(N) andalso N > 0,
        session_memory, Key, expected_positive_integer) end, Config),
    Config.

-doc """
Executes `zev_session_store:operation/0` against a server name/PID; returns the
store-contract result. A five-second deadline rejects expired queued work;
exit/timeout returns `{error, unavailable}`, possibly after a running operation
committed. Data is detached from request binaries to avoid retaining whole bodies.
""".
-spec request(gen_server:server_ref(), zev_session_store:operation()) -> zev_session_store:reply().
request(Server, Operation) ->
    %% The deadline also prevents a queued mutation executing after a timeout.
    Deadline = erlang:monotonic_time(millisecond) + 5000,
    try gen_server:call(Server, {request, Deadline, Operation}, 5000)
    catch exit:_ -> {error, unavailable}
    end.

-doc false.
init(Config) ->
    %% Suppress queued credentials in process inspection and VM crash dumps.
    process_flag(sensitive, true),
    schedule(Config),
    {ok, Config#{rows => #{}, expiry => gb_trees:empty()}}.

-doc false.
handle_call({request, Deadline, Operation}, _, State) ->
    Now = erlang:monotonic_time(millisecond),
    case Now < Deadline of
        false -> {reply, {error, unavailable}, State};
        true ->
            Clean = cleanup(Now, 128, State),
            {Reply, Next} = operate(Operation, Now, Clean),
            {reply, Reply, Next}
    end;
handle_call(_, _, State) -> {reply, {error, invalid}, State}.
-doc false.
handle_cast(_, State) -> {noreply, State}.
-doc false.
handle_info(cleanup, State) ->
    schedule(State),
    {noreply, cleanup(erlang:monotonic_time(millisecond), 128, State)};
handle_info(_, State) -> {noreply, State}.

%% OTP uses this for status inspection and crash reports. Redact the message,
%% reply, reason and debug log too: each can carry session application data.
-doc false.
format_status(Status) -> maps:map(fun(_, _) -> redacted end, Status).

schedule(#{cleanup_interval_ms := Interval}) -> erlang:send_after(Interval, self(), cleanup).

operate({create, Key, Data, Csrf}, Now, State) ->
    case zev_session_record:valid_new(Key, Data, Csrf, State) of
        ok ->
            #{rows := Rows, max_sessions := Max} = State,
            case {maps:is_key(Key, Rows), map_size(Rows) < Max} of
                {true, _} -> {{error, conflict}, State};
                {false, false} -> {{error, full}, State};
                {false, true} -> insert(Key, zev_session_record:new(Data, Csrf, Now, State), State)
            end;
        Error -> {Error, State}
    end;
operate({load, Key}, Now, State) ->
    case live(Key, Now, State) of
        {ok, Row, Next} -> {{ok, zev_session_record:snapshot(Row)}, Next};
        {not_found, Next} -> {not_found, Next}
    end;
operate({revoke, Key}, Now, State) ->
    case live(Key, Now, State) of
        {ok, _, Next} -> {ok, remove(Key, Next)};
        {not_found, Next} -> {{error, conflict}, Next}
    end;
operate({touch, Key, Version}, Now, State) ->
    case live(Key, Now, State) of
        {ok, #{version := Version} = Row, Next} ->
            insert(Key, zev_session_record:touch(Row, Now, Next), remove(Key, Next));
        %% The save that moved the version already extended this live session.
        {ok, Row, Next} -> {{ok, zev_session_record:snapshot(Row)}, Next};
        {not_found, Next} -> {{error, conflict}, Next}
    end;
operate({save, Key, Version, Data}, Now, State) ->
    case zev_session_record:valid_data(Data, State) of
        ok -> change(Key, Version, Now, State, fun(Row, S) ->
            insert(Key, zev_session_record:save(Row, Data, Now, S), remove(Key, S)) end);
        Error -> {Error, State}
    end;
operate({renew, Key, Version, NewKey, Data, Csrf}, Now, State) ->
    case zev_session_record:valid_new(NewKey, Data, Csrf, State) of
        ok -> change(Key, Version, Now, State, fun(_, #{rows := Rows} = S) ->
            case maps:is_key(NewKey, Rows) of
                true -> {{error, conflict}, S};
                false -> insert(NewKey, zev_session_record:new(Data, Csrf, Now, S), remove(Key, S))
            end
        end);
        Error -> {Error, State}
    end;
operate(_, _, State) -> {{error, invalid}, State}.

change(Key, Version, Now, State, Fun) ->
    case live(Key, Now, State) of
        {ok, #{version := Version} = Row, Next} -> Fun(Row, Next);
        {ok, _, Next} -> {{error, conflict}, Next};
        {not_found, Next} -> {{error, conflict}, Next}
    end.

live(Key, Now, #{rows := Rows} = State) ->
    case maps:find(Key, Rows) of
        {ok, #{deadline := Deadline} = Row} when Now < Deadline -> {ok, Row, State};
        {ok, _} -> {not_found, remove(Key, State)};
        error -> {not_found, State}
    end.

insert(Key, #{deadline := Deadline} = Row, #{rows := Rows, expiry := Tree} = State) ->
    {{ok, zev_session_record:snapshot(Row)}, State#{rows => Rows#{Key => Row},
        expiry => gb_trees:insert({Deadline, Key}, true, Tree)}}.
remove(Key, #{rows := Rows, expiry := Tree} = State) ->
    case maps:take(Key, Rows) of
        error -> State;
        {#{deadline := Deadline}, Remaining} ->
            State#{rows => Remaining, expiry => gb_trees:delete({Deadline, Key}, Tree)}
    end.

cleanup(_, 0, State) -> State;
cleanup(Now, Budget, #{expiry := Tree} = State) ->
    case gb_trees:is_empty(Tree) of
        true -> State;
        false -> case gb_trees:smallest(Tree) of
            {{Deadline, Key}, _} when Deadline =< Now -> cleanup(Now, Budget - 1, remove(Key, State));
            _ -> State
        end
    end.
