-module(zev_postgres).
-moduledoc """
PostgreSQL storage for `zev_store`. Pass `#{connection => Options, schema => Name}`
to `zev_store:open/3`. Options is an application-owned epgsql connection map
including host, username and database. TCP connections require `ssl => required`
and `{verify, verify_peer}` in `ssl_opts`. Supply the trusted CA and server
name as in the PostgreSQL guide. Local Unix sockets need no TLS. Name is a lowercase binary naming an existing, dedicated
schema in a UTF-8 database. Migration requires permission to create tables.

Dates use native dates. UTC timestamps use `timestamptz` constrained to whole seconds.
A store owns one session. Inside transactions, reading one row by primary key
reserves it for editing. A competing reader waits for the owner to finish, up
to the lock timeout. The adapter never replays a callback or a statement.
A failed schema operation returns its original error even if rollback
fails. In that case the adapter closes the session. Reopen the store
and inspect its plan before retrying.

A 500 ms lock timeout and a 5000 ms statement timeout apply to migrations
as well as regular work. Set `statement_timeout_ms` alongside `schema`
on a dedicated offline connection for longer index builds (1..2147483647).
Invalid adapter options return `{error, {invalid_option, postgres, Key, Reason}}`.

Ordinary and snapshot reads can share up to 16 prepared statements per
session in arrival order. Other queries still execute without caching. The adapter sets `plan_cache_mode` to `force_custom_plan` so
PostgreSQL plans for the current values, including the size of an `in` list.
This setting also applies to functions called through native SQL.
""".
-compile(warn_missing_doc).
-behaviour(zev_store_adapter).
-include_lib("epgsql/include/epgsql.hrl").
-export([open/1, close/1, plan/2, drift/2, migrate/2, begin_tx/1, begin_snapshot/1, commit/1, rollback/1,
         supports_scope/0, execute/4, select_sql/3, command/2, query/3]).

-doc false.
supports_scope() -> true.

-doc false.
open({temporary, Options}) -> connection(Options, temporary, 5000);
open(Config) when is_map(Config) ->
    case lists:sort(maps:keys(maps:without([connection, schema, statement_timeout_ms], Config))) of
        [] -> configure(Config);
        [Key | _] when is_atom(Key) -> invalid(Key, unknown_key);
        _ -> invalid(options, expected_atom_keys)
    end;
open(_) -> invalid(options, expected_map).

configure(#{schema := <<"pg_", _/binary>>}) -> {error, invalid_schema};
configure(#{schema := Schema} = Config) when is_binary(Schema), byte_size(Schema) =< 63 ->
    Timeout = maps:get(statement_timeout_ms, Config, 5000),
    case re:run(Schema, ~B/^[a-z][a-z0-9_]*\z/, [{capture, none}]) of
        nomatch -> {error, invalid_schema};
        match when is_integer(Timeout), Timeout > 0, Timeout =< 2147483647 ->
            connection(maps:get(connection, Config, undefined), Schema, Timeout);
        match -> invalid(statement_timeout_ms, expected_milliseconds)
    end;
configure(#{schema := _}) -> {error, invalid_schema};
configure(_) -> invalid(schema, required).

connection(#{host := Host, username := _, database := _} = Options, Schema, Timeout) ->
    case Host of
        {local, _} -> connect(Options, Schema, Timeout);
        _ ->
            TLS = maps:get(ssl_opts, Options, []),
            case maps:get(ssl, Options, false) of
                required ->
                    case is_list(TLS) andalso proplists:get_all_values(verify, TLS) =:= [verify_peer] of
                        true -> connect(Options, Schema, Timeout);
                        false -> invalid(ssl_opts, verify_peer_required)
                    end;
                _ -> invalid(ssl, required)
            end
    end;
connection(_, _, _) -> invalid(connection, expected_host_username_database).

invalid(Key, Reason) -> {error, {invalid_option, postgres, Key, Reason}}.

connect(Options, Schema, Timeout) ->
    try epgsql:connect(Options#{codecs => [], nulls => [null]}) of
        {ok, C} ->
            maybe
                ok ?= search_path(C, Schema),
                {ok, [{Name, IsTemp, Encoding, Writable}]} ?= query(C, ~"""
                    SELECT current_schema()::text,
                           current_schema()::regnamespace::oid = pg_my_temp_schema(),
                           current_setting('server_encoding'),
                           current_setting('session_replication_role') <> 'replica'
                    """, []),
                ok ?= server(Encoding, Writable),
                true ?= case Schema of
                    temporary -> IsTemp;
                    _ -> Name =:= Schema
                end,
                ok ?= commands(C, ["SET lock_timeout TO '500ms'",
                                   ["SET statement_timeout TO ", integer_to_list(Timeout)],
                                   "SET TIME ZONE 'UTC'",
                                   "SET DateStyle TO 'ISO, YMD'",
                                   "SET plan_cache_mode TO force_custom_plan"]),
                put({?MODULE, C}, #{}),
                {ok, C}
            else
                {error, _} = Error -> close(C), Error;
                _ -> close(C), {error, invalid_schema}
            end;
        {error, _} -> {error, unavailable}
    catch exit:_ -> {error, unavailable}
    end.

server(~"UTF8", true) -> ok;
server(~"UTF8", false) -> {error, replica_session};
server(_, _) -> {error, unsupported_server_encoding}.

%% Test migrations use the same DDL, confined to this session.
search_path(C, temporary) -> command(C, "SET search_path TO pg_temp");
search_path(C, Schema) -> command(C, ["SET search_path TO \"", Schema, "\""]).

-doc false.
close(C) ->
    erase({?MODULE, C}),
    epgsql:close(C).

-doc false.
plan(C, Schemas) -> zev_postgres_schema:plan(C, Schemas).

-doc false.
drift(Db, Schemas) -> zev_postgres_schema:drift(Db, Schemas).

-doc false.
migrate(C, Schemas) -> zev_postgres_schema:migrate(C, Schemas).

-doc false.
begin_tx(C) -> command(C, "BEGIN ISOLATION LEVEL READ COMMITTED").

-doc false.
begin_snapshot(C) ->
    %% A view has no writes to preserve. Establish one recovery point in
    %% the same round trip as BEGIN, before any model queries run.
    commands(C, ["BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY",
                 "SAVEPOINT zev_snapshot"]).

%% Send fixed setup commands together. Require a reply for every command.
commands(C, SQL) ->
    Expected = lists:duplicate(length(SQL), {ok, [], []}),
    try epgsql:squery(C, lists:join("; ", SQL)) of
        Expected -> ok;
        _ -> {error, unavailable}
    catch exit:_ -> {error, unavailable}
    end.

-doc false.
commit(C) -> command(C, ~"COMMIT").

-doc false.
rollback(C) -> command(C, "ROLLBACK").

-doc false.
command(C, SQL) ->
    try
        case epgsql:squery(C, SQL) of
            {ok, [], []} when SQL =:= ~"COMMIT" ->
                %% PostgreSQL can reply to COMMIT with a successful ROLLBACK.
                case epgsql:get_cmd_status(C) of
                    {ok, commit} -> ok;
                    _ -> {error, unavailable}
                end;
            {ok, [], []} -> ok;
            {error, Why} -> failure(Why)
        end
    catch exit:_ -> {error, unavailable}
    end.

-doc false.
query(C, SQL, Params) ->
    try rows(epgsql:equery(C, SQL, Params))
    catch exit:_ -> {error, unavailable}
    end.

rows({ok, _, _, Rows}) -> {ok, Rows};
rows({ok, _, Rows}) -> {ok, Rows};
rows({ok, _}) -> {ok, []};
rows({error, Why}) -> failure(Why).

%% The connection owner alone calls the adapter. Keep just SQL and driver
%% descriptions in that process, keyed by session. Never retain bound values.
read(C, SQL, Params) ->
    try
        case statement(C, SQL, get({?MODULE, C})) of
            {ok, Statement} -> rows(epgsql:prepared_query(C, Statement, Params));
            unnamed -> rows(epgsql:equery(C, SQL, Params));
            {error, Why} -> failure(Why)
        end
    catch exit:_ -> {error, unavailable}
    end.

statement(C, SQL, Cache) ->
    case Cache of
        #{SQL := Statement} -> {ok, Statement};
        _ when map_size(Cache) < 16, byte_size(SQL) =< 4096 ->
            Name = "zev_read_" ++ integer_to_list(map_size(Cache)),
            maybe
                {ok, Statement} ?= epgsql:parse(C, Name, SQL, []),
                put({?MODULE, C}, Cache#{SQL => Statement}),
                {ok, Statement}
            end;
        _ -> unnamed
    end.

failure(#error{code = ~"23505"}) -> {error, unique};
failure(#error{code = ~"23503"}) -> {error, reference};
failure(#error{code = Code}) when Code =:= ~"55P03"; Code =:= ~"40P01" -> {error, busy};
failure(_) -> {error, unavailable}.

-doc false.
select_sql(C, SQL, Params) ->
    zev_sql:savepoint(fun(Q) -> command(C, Q) end,
                      fun() -> report(C, SQL, Params) end).

%% Check the server's expected types before asking the driver process
%% to encode values. A bad argument must not take down the session.
report(C, SQL, Params) ->
    try
        case epgsql:parse(C, SQL) of
            {ok, #statement{types = Types} = Statement} ->
                case parameters(Types, Params) of
                    true -> report_rows(epgsql:prepared_query(C, Statement, Params));
                    false ->
                        case epgsql:sync(C) of
                            ok -> {error, invalid_parameters};
                            _ -> {error, unavailable}
                        end
                end;
            Error -> report_rows(Error)
        end
    catch exit:_ -> {error, unavailable}
    end.

parameters([], []) -> true;
parameters([T | Types], [V | Values]) ->
    accepts(T, V) andalso parameters(Types, Values);
parameters(_, _) -> false.

accepts(_, null) -> true;
accepts(int2, V) -> is_integer(V) andalso V >= -32768 andalso V =< 32767;
accepts(int4, V) -> is_integer(V) andalso V >= -2147483648 andalso V =< 2147483647;
accepts(int8, V) -> is_integer(V);
accepts(T, V) when T =:= text; T =:= varchar -> is_binary(V);
accepts(bool, V) -> is_boolean(V);
accepts(date, V) -> zev_model:valid(date, V);
accepts(T, V) when T =:= timestamp; T =:= timestamptz -> zev_model:valid(timestamp, V);
accepts(_, _) -> false.

report_rows({ok, _, Rows}) -> {ok, Rows};
report_rows({error, #error{code = Code, message = Message} = Why}) ->
    case failure(Why) of
        {error, busy} = Error -> Error;
        _ -> {error, {sql, Code, Message}}
    end;
report_rows(_) -> {error, unavailable}.

-doc false.
execute(C, Spec, Op, snapshot) ->
    case run(C, Spec, Op, snapshot) of
        {ok, _} = Result -> Result;
        {error, _} = Error ->
            %% ROLLBACK TO keeps both the savepoint and the repeatable-read view.
            case command(C, "ROLLBACK TO SAVEPOINT zev_snapshot") of
                ok -> Error;
                _ -> {error, unavailable}
            end
    end;
execute(C, Spec, Op, transaction) ->
    zev_sql:savepoint(fun(SQL) -> command(C, SQL) end,
                      fun() -> run(C, Spec, Op, transaction) end);
execute(C, Spec, Op, standalone) ->
    run(C, Spec, Op, standalone).

run(C, Spec, {save_all, Ops}, transaction) ->
    zev_sql:batch(postgres, Spec, Ops, fun(Columns, SQL, Params) ->
        batch(C, Columns, SQL, Params)
    end);
run(C, Spec, Op, Mode) ->
    zev_sql:execute(postgres, Spec, Op, fun(Columns, SQL, Params) ->
        maybe
            {ok, Rows} ?= model_query(C, Mode, Spec, Op, SQL, Params),
            {ok, [row(Columns, R) || R <- Rows]}
        end
    end).

row(Columns, Tuple) ->
    #{K => decode(V) || {K, _} <- Columns && V <- tuple_to_list(Tuple)}.

%% A stale update returns zero rows. Later writes may already have run.
%% The surrounding savepoint covers those too.
batch(C, Columns, SQL, Params) ->
    Decode = fun
        ({ok, 1, [R]}) -> {ok, row(Columns, R)};
        ({ok, 0, []}) -> {error, conflict};
        ({error, Why}) -> failure(Why)
    end,
    try
        case epgsql:parse(C, SQL) of
            {ok, Statement} ->
                {_, Replies} = epgsql:execute_batch(C, Statement, Params),
                zev_store_adapter:map_changes(Decode, Replies);
            {error, Why} -> failure(Why)
        end
    catch exit:_ -> {error, unavailable}
    end.

%% epgsql decodes whole seconds as floats. Only timestamps have this shape.
decode({Date, {H, M, S}}) -> {Date, {H, M, trunc(S)}};
decode(Value) -> Value.

%% A scoped lookup appends ownership predicates to the primary key.
%% Reserve the row even when those predicates include parent subqueries.
model_query(C, transaction, Spec, {select, [{id, eq, _} | Rest], _, _}, SQL, Params)
        when Rest =:= []; is_map_key(scoped, Spec) ->
    query(C, zev_sql:generated([SQL, " FOR UPDATE"]), Params);
model_query(C, Mode, _, Op, SQL, Params)
        when Mode =/= transaction, (element(1, Op) =:= select orelse element(1, Op) =:= summary) ->
    read(C, zev_sql:generated(iolist_to_binary(SQL)), Params);
model_query(C, _, _, _, SQL, Params) ->
    query(C, zev_sql:generated(SQL), Params).
