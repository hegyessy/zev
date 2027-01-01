-module(zev_pool).
-moduledoc """
A fixed number of supervised store connections. Add a child specification to
the application's supervisor. Prepare the database separately with a direct
store. Connections open asynchronously and check the plan before serving work.

A missing adapter leaves only its diagnostic in the child specification.
Driver failures during connection and retry report the missing module without
the settings. For a loadable adapter, OTP supervisor events can still carry
the setup function and its captured options in the raw event. The standard
formatter prints the function without those options. If you archive raw
events, use `{zev_pool, start_link, [lending, fun lending_db:options/0]}` as
the child start instruction. Load credentials inside `options/0` so the
supervisor never receives them.

    zev_pool:child_spec(lending, #{models => library:models(),
                                   database => "library.sqlite3"}).

    zev_pool:run(lending, fun(Store) ->
        library:checkout(Store, BookId, MemberId, Due)
    end).
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([child_spec/2, start_link/2, status/1, retirements/1, run/2, run/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-record(pool, {open, timeout, slots = #{}, failure = unavailable, waiting = [],
    retired = #{startup => 0, lease_timeout => 0, borrower_exit => 0, worker_exit => 0}}).
-record(waiter, {from, until, ref, timer, offered = false}).

-define(MAX_WAITERS, 128).

-doc """
`database` is the adapter's open argument. Use a file for SQLite or
a dedicated schema for PostgreSQL. A private in-memory database cannot
be shared or recovered. Size defaults to one. `timeout` limits a lease in
milliseconds, default 5000. Connection setup gets five seconds per attempt.
Retries start at 250 ms and back off to one attempt per slot every 5 seconds.

An `adapter` that is misspelled or missing from the build stops the pool
from starting, with `{adapter_unavailable, Adapter}` as the reason. A driver
missing underneath a present adapter is found on connecting. The pool keeps
retrying and reports `{error, {driver_unavailable, Module}}`. Neither error
includes the `database` options.
""".
-type options() :: #{models := [module()], database := term(), adapter => module(),
                     size => pos_integer(), timeout => pos_integer()}.

-doc "A permanent worker for an OTP supervisor.".
-spec child_spec(atom(), options()) -> supervisor:child_spec().
child_spec(Name, Options) ->
    %% OTP includes the start arguments in a supervisor's start_error event.
    %% Even a fun's captured variables survive in the raw event. When the
    %% adapter is absent, retain only the diagnostic in the child spec.
    Adapter = case Options of #{adapter := A} -> A; _ -> zev_sqlite end,
    Setup = case zev_connection:adapter(Adapter) of
        ok -> fun() -> Options end;
        {error, _} = Failure -> fun() -> Failure end
    end,
    #{id => Name, start => {?MODULE, start_link, [Name, Setup]}}.

-doc "Start a named pool. The setup function runs when the pool starts.".
-spec start_link(atom(), fun(() -> options() |
    {error, {adapter_unavailable, module()} | invalid_adapter})) -> gen_server:start_ret().
start_link(Name, Setup) -> gen_server:start_link({local, Name}, ?MODULE, Setup, []).

-doc """
Return counts of idle and borrowed connections, or the latest startup
error if no connection is ready. A busy pool can still be healthy.
""".
-spec status(atom()) -> {ok, #{idle := non_neg_integer(), borrowed := non_neg_integer()}} | {error, term()}.
status(Name) -> request(Name, status).

-doc """
Count connections removed since this pool started. Available even while
reconnecting. `startup` counts failures and timeouts before readiness.
After readiness the first signal the pool observes determines the counter
(`worker_exit`, `borrower_exit` or `lease_timeout`). These counts contain no
driver reasons or connection settings and say nothing about commit outcome.
""".
-spec retirements(atom()) -> {ok, #{startup := non_neg_integer(), lease_timeout := non_neg_integer(),
    borrower_exit := non_neg_integer(), worker_exit := non_neg_integer()}} | {error, unavailable}.
retirements(Name) -> request(Name, retirements).

-doc """
Borrow a store for one operation in this process. The handle expires on
return. Use the supplied store for all work, including transactions and
snapshots. Close and migrate only direct stores.

At capacity return `{error, busy}` immediately. If no connection is ready,
return the startup error. A lost or expired session returns
`{error, unavailable}`. A write may have committed. Never replay it blindly.
A transaction that returns `{error, busy}` was rolled back, and its
connection goes back to the pool.
Expiry reclaims the connection but cannot interrupt application code.
Exceptions in the callback propagate.
""".
-spec run(atom(), fun((zev_store:store()) -> T)) -> T | {error, term()}.
run(Name, Fun) ->
    run(Name, #{}, Fun).

-doc """
Wait up to `wait` milliseconds for a busy pool, in arrival order.
Zero (the default) behaves like `run/2`. At most 128 callers can queue.
A full queue or expired wait returns `{error, busy}`. Startup errors
return immediately. The pool's `timeout` limits the lease separately.
Unknown options and invalid waits return `{error, invalid_run_options}`.

    zev_pool:run(catalogue, #{wait => 50}, fun(Db) ->
        zev_store:get(Db, book, Id)
    end).

The callback runs at most once in the calling process. Its result can
itself be `{error, busy}`. Do not use that result to retry a write.
""".
-spec run(atom(), #{wait => 0..16#ffffffff}, fun((zev_store:store()) -> T)) ->
    T | {error, term()}.
run(Name, Options, Fun) ->
    case checkout(Name, Options) of
        {ok, Store} -> execute(Store, Fun);
        Error -> Error
    end.

checkout(Name, Options) when Options =:= #{}; Options =:= #{wait => 0} ->
    checkout_offer(Name, borrow, now_ms() + 1000);
checkout(Name, #{wait := Wait} = Options)
        when map_size(Options) =:= 1, is_integer(Wait), Wait > 0, Wait =< 16#ffffffff ->
    checkout_offer(Name, wait, now_ms() + Wait);
checkout(_, _) -> {error, invalid_run_options}.

%% Even a non-queueing checkout must accept its offer before the lease
%% starts. Otherwise a late reply reserves a worker for an absent borrower.
checkout_offer(Name, Mode, Until) ->
    Timeout = case Mode of borrow -> unavailable; wait -> busy end,
    case before(Name, {Mode, Until}, Until, Timeout) of
        {ok, {{Pid, Ref}, _, none}} = Offer ->
            Accepted = before(Name, {accept, Pid, Ref}, Until, Timeout),
            case {now_ms() < Until, Accepted} of
                {true, ok} -> Offer;
                {true, Error} -> decline(Name, Pid, Ref, Error);
                {false, _} -> decline(Name, Pid, Ref, {error, Timeout})
            end;
        {error, busy} when Mode =:= borrow ->
            case now_ms() < Until of
                true -> {error, busy};
                false -> {error, unavailable}
            end;
        Error -> Error
    end.

now_ms() -> erlang:monotonic_time(millisecond).

before(Name, Message, Until, Timeout) ->
    case Until - now_ms() of
        Left when Left > 0 ->
            try gen_server:call(Name, Message, Left)
            catch
                exit:{timeout, _} -> {error, Timeout};
                exit:_ -> {error, unavailable}
            end;
        _ -> {error, Timeout}
    end.

%% Acceptance may have crossed the caller's deadline. No user code has run.
decline(Name, Pid, Ref, Error) ->
    gen_server:cast(Name, {decline, Pid, Ref}),
    Error.

execute({{Pid, Ref}, _, none} = Store, Fun) ->
    try Fun(Store) of
        Result ->
            case request(Pid, {release, Ref}) of
                ok -> Result;
                Error -> Error
            end
    catch Class:Reason:Stack ->
        _ = request(Pid, {release, Ref}),
        erlang:raise(Class, Reason, Stack)
    end.

request(Server, Message) ->
    try gen_server:call(Server, Message, 1000)
    catch exit:_ -> {error, unavailable}
    end.

-doc false.
init(Setup) ->
    process_flag(trap_exit, true),
    %% The options may contain credentials. Never include them in a failed
    %% match, a function_clause stack frame or a supervisor start error.
    case try Setup() catch _:_ -> failed end of
        failed -> {error, pool_setup_failed};
        {error, {adapter_unavailable, A}} = Error when is_atom(A) -> Error;
        {error, invalid_adapter} -> {error, invalid_pool_options};
        Options -> configure(Options)
    end.

configure(#{models := [_ | _] = Models, database := Database} = Options) ->
    Size = maps:get(size, Options, 1),
    Timeout = maps:get(timeout, Options, 5000),
    Adapter = maps:get(adapter, Options, zev_sqlite),
    maybe
        true ?= is_integer(Size) andalso Size > 0,
        true ?= is_integer(Timeout) andalso Timeout > 0 andalso Timeout =< 16#ffffffff,
        true ?= is_atom(Adapter) andalso model_list(Models),
        true ?= maps:without([adapter, models, database, size, timeout], Options) =:= #{},
        %% A packaging mistake does not heal. Refuse to start instead of retrying.
        ok ?= zev_connection:adapter(Adapter),
        Schemas = zev_model:schemas(Models),
        Open = fun() -> zev_connection:worker(Adapter, Database, Schemas) end,
        [self() ! {connect, 250} || _ <- lists:seq(1, Size)],
        {ok, #pool{open = Open, timeout = Timeout}}
    else
        false -> {error, invalid_pool_options};
        {error, _} = Unavailable -> Unavailable
    end;
configure(_) -> {error, invalid_pool_options}.

model_list([]) -> true;
model_list([M | Rest]) when is_atom(M) -> model_list(Rest);
model_list(_) -> false.

-doc false.
handle_call(retirements, _, #pool{retired = Counts} = S) -> {reply, {ok, Counts}, S};
handle_call({accept, Pid, Ref}, {Caller, _}, #pool{slots = Slots} = S) ->
    case Slots of
        #{Pid := #waiter{ref = Ref, from = {Caller, _}, offered = true,
                         until = Until, timer = Timer}} ->
            case now_ms() < Until of
                true ->
                    erlang:cancel_timer(Timer),
                    {reply, ok, lease(Pid, Ref, S)};
                false -> {reply, {error, busy}, withdraw(Pid, Ref, S)}
            end;
        _ -> {reply, {error, unavailable}, S}
    end;
handle_call(Request, From, #pool{slots = Slots, failure = Reason} = S) ->
    Idle = [P || P := idle <- Slots],
    Active = active(Slots),
    case {Request, Active, Idle} of
        {_, 0, _} -> {reply, {error, Reason}, S};
        {status, _, _} ->
            {reply, {ok, #{idle => length(Idle), borrowed => Active - length(Idle)}}, S};
        {{borrow, Until}, _, []} when is_integer(Until) -> {reply, {error, busy}, S};
        {{Mode, Until}, _, _} when (Mode =:= wait orelse Mode =:= borrow), is_integer(Until) ->
            wait_for_store(From, Until, Idle, S);
        _ -> {reply, {error, invalid_request}, S}
    end.

active(Slots) ->
    map_size(Slots) - length([ok || _ := {opening, _, _} <- Slots]).

lease(Pid, Ref, #pool{slots = Slots, timeout = Timeout} = S) ->
    Timer = erlang:start_timer(Timeout, self(), Pid),
    S#pool{slots = Slots#{Pid := {Ref, Timer}}}.

%% The small fixed bound also limits the cost of removal on timeout or DOWN.
wait_for_store(From, Until, Idle, #pool{waiting = Waiting} = S) ->
    Left = Until - now_ms(),
    case Left > 0 andalso Left =< 16#ffffffff andalso length(Waiting) < ?MAX_WAITERS of
        false -> {reply, {error, busy}, S};
        true ->
            Ref = monitor(process, element(1, From)),
            Timer = erlang:start_timer(Until, self(), {wait, Ref}, [{abs, true}]),
            W = #waiter{from = From, until = Until, ref = Ref, timer = Timer},
            case Idle of
                [] -> {noreply, S#pool{waiting = Waiting ++ [W]}};
                [Pid | _] -> {noreply, offer(Pid, W, S)}
            end
    end.

available(Pid, #pool{waiting = [], slots = Slots} = S) ->
    S#pool{slots = Slots#{Pid := idle}};
available(Pid, #pool{waiting = [W | Rest]} = S) ->
    offer(Pid, W, S#pool{waiting = Rest}).

offer(Pid, #waiter{from = {Caller, _}, until = Until, ref = Ref} = W,
      #pool{slots = Slots} = S) ->
    case now_ms() < Until andalso is_process_alive(Caller) of
        false ->
            expire(W),
            available(Pid, S);
        true ->
            gen_server:cast(Pid, {offer, Caller, Ref, Until}),
            S#pool{slots = Slots#{Pid := W}}
    end.

expire(#waiter{from = From} = W) ->
    cleanup(W),
    gen_server:reply(From, {error, busy}).

%% A cancelled timer message can arrive after acceptance. Only pending
%% offers and queued requests match here, never an active lease.
remove_waiter(Ref, #pool{slots = Slots, waiting = Waiting} = S) ->
    case [P || P := #waiter{ref = R} <- Slots, R =:= Ref] of
        [Pid] -> withdraw(Pid, Ref, S);
        [] ->
            case lists:keytake(Ref, #waiter.ref, Waiting) of
                {value, W, Rest} ->
                    expire(W),
                    S#pool{waiting = Rest};
                false -> S
            end
    end.

%% This cast and the next offer come from the same process, in order.
withdraw(Pid, Ref, #pool{slots = Slots} = S) ->
    cleanup(maps:get(Pid, Slots)),
    gen_server:cast(Pid, {withdraw, Ref}),
    available(Pid, S).

-doc false.
handle_info({connect, Delay}, #pool{open = Open, slots = Slots} = S) ->
    {ok, Pid} = Open(),
    Timer = erlang:start_timer(5000, self(), Pid),
    {noreply, S#pool{slots = Slots#{Pid => {opening, Timer, Delay}}}};
%% Only the pool replies to a timed checkout. A worker can die between
%% preparing its handle and the caller accepting it.
handle_info({offered, {{Pid, Ref}, _, none} = Store}, #pool{slots = Slots} = S) ->
    case Slots of
        #{Pid := #waiter{ref = Ref, from = From, offered = false, until = Until} = W} ->
            case now_ms() < Until of
                true ->
                    gen_server:reply(From, {ok, Store}),
                    {noreply, S#pool{slots = Slots#{Pid := W#waiter{offered = true}}}};
                false -> {noreply, withdraw(Pid, Ref, S)}
            end;
        _ -> {noreply, S}
    end;
handle_info({ready, Pid}, #pool{slots = Slots} = S) ->
    case Slots of
        #{Pid := {opening, Timer, _}} ->
            erlang:cancel_timer(Timer),
            {noreply, available(Pid, S#pool{failure = unavailable})};
        _ -> {noreply, S}
    end;
handle_info({failed, _, Reason}, S) ->
    {noreply, S#pool{failure = Reason}};
handle_info({released, Pid, Ref, From}, #pool{slots = Slots} = S) ->
    case Slots of
        #{Pid := {Ref, Timer}} ->
            cleanup({Ref, Timer}),
            gen_server:reply(From, ok),
            {noreply, available(Pid, S)};
        _ -> {noreply, S}
    end;
handle_info({'DOWN', Ref, process, _, _}, #pool{slots = Slots} = S) ->
    case [P || P := {R, _} <- Slots, R =:= Ref] of
        [Pid] -> retire(Pid, borrower_exit, S);
        [] -> {noreply, remove_waiter(Ref, S)}
    end;
handle_info({timeout, _, {wait, Ref}}, S) ->
    {noreply, remove_waiter(Ref, S)};
handle_info({timeout, Timer, Pid}, #pool{slots = Slots} = S) ->
    case Slots of
        #{Pid := {opening, Timer, _}} -> retire(Pid, startup, S);
        #{Pid := {_, Timer}} -> retire(Pid, lease_timeout, S);
        _ -> {noreply, S}
    end;
handle_info({'EXIT', Pid, _}, S) ->
    retire(Pid, worker_exit, S);
handle_info(_, S) -> {noreply, S}.

%% Remove first so a late release cannot lend a dying session to another
%% caller. The eventual EXIT of an already retired worker is harmless.
retire(Pid, Signal, #pool{slots = Slots, retired = Counts} = S) ->
    case maps:take(Pid, Slots) of
        {Slot, Remaining} ->
            case Slot of
                #waiter{from = From, offered = false} -> gen_server:reply(From, {error, unavailable});
                _ -> ok
            end,
            cleanup(Slot),
            exit(Pid, kill),
            Delay = case Slot of {opening, _, Ms} -> Ms; _ -> 250 end,
            erlang:send_after(Delay, self(), {connect, min(5000, Delay * 2)}),
            Cause = case Slot of {opening, _, _} -> startup; _ -> Signal end,
            Retired = Counts#{Cause := maps:get(Cause, Counts) + 1},
            {noreply, after_loss(S#pool{slots = Remaining, retired = Retired})};
        error -> {noreply, S}
    end.

after_loss(#pool{slots = Slots, waiting = Waiting, failure = Reason} = S) ->
    case active(Slots) of
        0 ->
            lists:foreach(fun(#waiter{from = From} = W) ->
                cleanup(W),
                gen_server:reply(From, {error, Reason})
            end, Waiting),
            S#pool{waiting = []};
        _ -> S
    end.

cleanup(idle) -> ok;
cleanup(#waiter{ref = Ref, timer = Timer}) -> cleanup({Ref, Timer});
cleanup({opening, Timer, _}) -> erlang:cancel_timer(Timer);
cleanup({Ref, Timer}) ->
    demonitor(Ref, [flush]),
    erlang:cancel_timer(Timer).

-doc false.
handle_cast({decline, Pid, Ref}, #pool{slots = Slots} = S) ->
    case Slots of
        #{Pid := #waiter{ref = Ref}} -> {noreply, withdraw(Pid, Ref, S)};
        #{Pid := {Ref, _}} -> {noreply, withdraw(Pid, Ref, S)};
        _ -> {noreply, S}
    end;
handle_cast(_, S) -> {noreply, S}.

-doc false.
terminate(_, #pool{slots = Slots}) ->
    [exit(P, kill) || P := _ <- Slots],
    ok.
