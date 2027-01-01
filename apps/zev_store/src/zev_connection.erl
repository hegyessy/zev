-module(zev_connection).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([open/3, worker/3, adapter/1, call/2, scope/3, discard/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_info/2, handle_cast/2, terminate/2]).

-record(state, {adapter, db, schemas, ready = false, owner = none, pool = none, borrower = none}).

-doc false.
open(Adapter, Options, Schemas) ->
    case gen_server:start_link(?MODULE, {Adapter, Options, Schemas}, []) of
        {ok, Pid} -> {ok, {Pid, Schemas, none}};
        Error -> Error
    end.

-doc false.
worker(Adapter, Database, Schemas) ->
    Open = fun() -> connect(Adapter, Database) end,
    gen_server:start_link(?MODULE, {pool, self(), Adapter, Open, Schemas}, []).

%% A release can omit an adapter, or a configuration can misspell it.
-doc false.
adapter(Adapter) when is_atom(Adapter) ->
    case code:ensure_loaded(Adapter) =:= {module, Adapter}
         andalso erlang:function_exported(Adapter, open, 1) of
        true -> ok;
        false -> {error, {adapter_unavailable, Adapter}}
    end;
adapter(_) -> {error, invalid_adapter}.

%% The settings can hold credentials, and the stack frame of an undefined
%% or mismatched call carries its arguments. Name the missing module and
%% drop the exception. Never return, log or re-raise it.
connect(Adapter, Options) ->
    maybe
        ok ?= adapter(Adapter),
        try Adapter:open(Options) of
            {ok, _} = Opened -> Opened;
            {error, _} = Error -> Error;
            _ -> {error, {adapter_failed, Adapter}}
        catch
            error:undef:Stack -> {error, missing(Adapter, Stack)};
            _:_ -> {error, {adapter_failed, Adapter}}
        end
    end.

missing(_, [{Module, _, _, _} | _]) when is_atom(Module) -> {driver_unavailable, Module};
missing(Adapter, _) -> {adapter_failed, Adapter}.

-doc false.
call({Pid, _, Lease} = Store, Operation) ->
    zev_inspect:observe(Store, Operation, fun(Request) -> request(Pid, Lease, Request) end).

%% A restriction belongs to a handle, never to the pooled connection.
request({scoped, Connection}, Lease, Operation) ->
    request(Connection, Lease, {scoped, Operation});
request({Pid, Ref}, Lease, Operation) ->
    try gen_server:call(Pid, {pooled, Ref, Lease, Operation}, infinity)
    catch exit:_ -> {error, unavailable}
    end;
request(Pid, Lease, Operation) ->
    try gen_server:call(Pid, {Lease, Operation}, infinity)
    catch
        exit:{noproc, _} -> {error, unavailable};
        exit:{normal, _} -> {error, unavailable}
    end.

%% A disposable store must also close if a failed test left a worker
%% inside a transaction. Terminating the session rolls back its work.
-doc false.
discard({Pid, _, none}) ->
    try gen_server:stop(Pid)
    catch exit:noproc -> ok end.

%% Run user code in its original process. Only the lease can use the connection
%% while the callback runs. The monitor covers an untrappable caller exit.
-doc false.
scope(Store, Mode, Fun) ->
    case call(Store, {reserve, Mode}) of
        {ok, Lease} ->
            Handle = setelement(3, Store, Lease),
            try Fun(Handle) of
                Result -> finish(Handle, action(Mode, Result), Result)
            catch Class:Reason:Stack ->
                _ = call(Handle, rollback),
                erlang:raise(Class, Reason, Stack)
            end;
        Error -> Error
    end.

action(transaction, ok) -> commit;
action(transaction, {ok, _}) -> commit;
action(_, _) -> rollback.

finish(Handle, Action, Result) ->
    case call(Handle, Action) of
        ok -> Result;
        Error -> Error
    end.

-doc false.
init({pool, Pool, A, Open, Schemas}) ->
    process_flag(trap_exit, true),
    {ok, #state{pool = Pool, adapter = A, schemas = Schemas}, {continue, Open}};
init({A, Options, Schemas}) ->
    %% A linked driver can exit on a lost connection, including during COMMIT.
    process_flag(trap_exit, true),
    case connect(A, Options) of
        {ok, Db} -> {ok, #state{adapter = A, db = Db, schemas = Schemas}};
        {error, _} = Error -> Error
    end.

%% The closure holds the connection settings and cannot raise. Check the
%% plan in a second step, so a crash report never names it as the last message.
-doc false.
handle_continue(plan, #state{pool = Pool, adapter = A, db = Db, schemas = Models} = S) ->
    case A:plan(Db, Models) of
        {ok, []} ->
            Pool ! {ready, self()},
            {noreply, S#state{ready = true}};
        {ok, Steps} -> failed({migration_required, Steps}, S);
        {error, Reason} -> failed(Reason, S)
    end;
handle_continue(Connect, S) ->
    case Connect() of
        {ok, Db} -> {noreply, S#state{db = Db}, {continue, plan}};
        {error, Reason} -> failed(Reason, S)
    end.

failed(Reason, #state{pool = Pool} = S) ->
    Pool ! {failed, self(), Reason},
    {stop, normal, S}.

-doc false.
handle_call({release, Ref}, {Pid, _} = From,
            #state{pool = Pool, borrower = {Pid, Ref}, owner = none} = S) ->
    Pool ! {released, self(), Ref, From},
    {noreply, S#state{borrower = none}};
handle_call({pooled, Ref, Lease, Op}, {Pid, _} = From, #state{borrower = {Pid, Ref}} = S)
        when Op =/= close, Op =/= migrate ->
    operation({Lease, Op}, From, S);
handle_call(Request, From, #state{pool = none} = S) ->
    operation(Request, From, S);
handle_call(_, _, S) -> {reply, {error, invalid_lease}, S}.

operation({Lease, {scoped, Op}}, From, #state{adapter = A} = S)
        when element(1, Op) =:= execute; element(1, Op) =:= reserve;
             Op =:= commit; Op =:= rollback ->
    case erlang:function_exported(A, supports_scope, 0) andalso A:supports_scope() of
        true -> operation({Lease, scoped(Op)}, From, S);
        false -> {reply, {error, unsupported}, S}
    end;
operation({_, {scoped, _}}, _, S) -> {reply, {error, unsupported}, S};
operation({{transaction, _} = Lease, {select_sql, SQL, Params}}, {Pid, _},
            #state{owner = {Pid, Lease}, adapter = A, db = Db} = S) ->
    case erlang:function_exported(A, select_sql, 3) of
        true -> reply(A:select_sql(Db, SQL, Params), S);
        false -> {reply, {error, unsupported}, S}
    end;
operation({_, {select_sql, _, _}}, _, S) ->
    {reply, {error, invalid_transaction}, S};
operation({none, Op}, {Pid, _}, #state{owner = none} = S) ->
    dispatch(Op, Pid, S);
operation({{Mode, _} = Lease, Op}, {Pid, _}, #state{owner = {Pid, Lease}} = S) ->
    case Op of
        {execute, Model, Query} -> execute(Mode, Model, Query, S);
        commit when Mode =:= transaction -> finish_lease(commit, S);
        rollback -> finish_lease(rollback, S);
        _ -> {reply, {error, in_transaction}, S}
    end;
operation({none, _}, _, S) -> {reply, {error, busy}, S};
operation(_, _, S) -> {reply, {error, invalid_transaction}, S}.

%% Keep the distinction for adapters that reserve individual rows on
%% scoped lookups. Never change the registered schemas on the connection.
scoped({execute, Model, Query}) -> {execute, {scoped, Model}, Query};
scoped(Control) -> Control.

dispatch(close, _, S) -> {stop, normal, ok, S};
dispatch(drift, _, #state{adapter = A, db = Db, schemas = Schemas} = S) ->
    case erlang:function_exported(A, drift, 2) of
        false -> {reply, {error, unsupported}, S};
        true ->
            %% Even a clean journal cannot certify the current models.
            %% Recheck the plan on the next data request.
            {reply, A:drift(Db, Schemas), S#state{ready = false}}
    end;
dispatch(plan, _, #state{adapter = A, db = Db, schemas = Schemas} = S) ->
    Plan = A:plan(Db, Schemas),
    {reply, Plan, S#state{ready = Plan =:= {ok, []}}};
dispatch(migrate, _, #state{adapter = A, db = Db, schemas = Schemas} = S) ->
    Result = A:migrate(Db, Schemas),
    {reply, Result, S#state{ready = Result =:= ok}};
dispatch(Op, Pid, #state{ready = false, adapter = A, db = Db, schemas = Schemas} = S) ->
    case A:plan(Db, Schemas) of
        {ok, []} -> dispatch(Op, Pid, S#state{ready = true});
        {ok, Steps} -> {reply, {error, {migration_required, Steps}}, S};
        Error -> {reply, Error, S}
    end;
dispatch({reserve, Mode}, Pid, #state{adapter = A, db = Db} = S) ->
    case reserve(Mode, A, Db) of
        ok ->
            Lease = {Mode, monitor(process, Pid)},
            {reply, {ok, Lease}, S#state{owner = {Pid, Lease}}};
        %% Snapshot setup can fail between BEGIN and the recovery point.
        {error, unavailable} = Error when Mode =:= snapshot -> {stop, normal, Error, S};
        Error -> {reply, Error, S}
    end;
dispatch({execute, Model, Op}, _, S) ->
    execute(standalone, Model, Op, S).

reserve(transaction, A, Db) -> A:begin_tx(Db);
reserve(snapshot, A, Db) ->
    case erlang:function_exported(A, begin_snapshot, 1) of
        true -> A:begin_snapshot(Db);
        false -> {error, unsupported}
    end.

%% Keep lease checks, snapshot restrictions and connection retirement
%% on the ordinary execution path, even for inspected reads.
execute(Mode, Model, {inspect, Op}, S) when element(1, Op) =:= select; element(1, Op) =:= summary ->
    case zev_sql:capture(fun() -> execute(Mode, Model, Op, S) end) of
        {{reply, Result, Next}, SQL} -> {reply, {inspected, Result, SQL}, Next};
        {{stop, Reason, Result, Next}, SQL} -> {stop, Reason, {inspected, Result, SQL}, Next}
    end;
%% Only model reads may reach an adapter through a snapshot.
execute(snapshot, _, Op, S) when element(1, Op) =/= select, element(1, Op) =/= summary ->
    {reply, {error, read_only}, S};
execute(Mode, Model, Op, #state{adapter = A, db = Db, schemas = Schemas} = S) ->
    Spec = case Model of
        {scoped, M} -> (maps:get(M, Schemas))#{scoped => true};
        M -> maps:get(M, Schemas)
    end,
    reply(A:execute(Db, Spec, Op, Mode), S).

%% Retire the connection if a storage failure might have ended a native
%% transaction. A subsequent write must never escape into autocommit.
reply({error, unavailable} = Error, #state{owner = Owner} = S) when Owner =/= none ->
    {stop, normal, Error, S};
reply(Result, S) -> {reply, Result, S}.

finish_lease(Action, #state{owner = {_, {_, Ref}}, adapter = A, db = Db} = S) ->
    demonitor(Ref, [flush]),
    case A:Action(Db) of
        ok -> {reply, ok, S#state{owner = none}};
        %% A busy COMMIT wrote nothing and left the transaction open. Once
        %% the rollback succeeds the outcome is certain and the session is
        %% reusable. Otherwise retire it without claiming either.
        {error, busy} = Busy when Action =:= commit ->
            case A:rollback(Db) of
                ok -> {reply, Busy, S#state{owner = none}};
                _ -> {stop, normal, {error, unavailable}, S}
            end;
        Error -> {stop, normal, Error, S}
    end.

-doc false.
handle_info({'DOWN', Ref, process, Pid, _}, #state{owner = {Pid, {_, Ref}}} = S) ->
    case finish_lease(rollback, S) of
        {reply, ok, Next} -> {noreply, Next};
        {stop, normal, _, Next} -> {stop, normal, Next}
    end;
handle_info({'EXIT', Db, _}, #state{db = Db} = S) -> {stop, normal, S};
handle_info(_, S) -> {noreply, S}.

-doc false.
handle_cast({offer, Caller, Ref, Until},
            #state{pool = Pool, borrower = none, schemas = Schemas} = S) when is_pid(Pool) ->
    case erlang:monotonic_time(millisecond) < Until of
        true ->
            Pool ! {offered, {{self(), Ref}, Schemas, none}},
            {noreply, S#state{borrower = {Caller, Ref}}};
        false -> {noreply, S}
    end;
handle_cast({withdraw, Ref}, #state{borrower = {_, Ref}, owner = none} = S) ->
    {noreply, S#state{borrower = none}};
handle_cast({borrow, {Pid, _} = From, Ref}, #state{borrower = none, schemas = Schemas} = S) ->
    gen_server:reply(From, {ok, {{self(), Ref}, Schemas, none}}),
    {noreply, S#state{borrower = {Pid, Ref}}};
handle_cast(_, S) -> {noreply, S}.

-doc false.
terminate(_, #state{db = undefined}) -> ok;
terminate(_, #state{adapter = A, db = Db}) -> A:close(Db).
