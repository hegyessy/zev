%% A baton identifies the server-side SQLite connection. Rotate it even on
%% handled errors and never start a new stream for an in-transaction request.
-module(zev_libsql_hrana).
-moduledoc false.
-compile(warn_missing_doc).
-export([start/2, finish/2, discard/1, standalone/3, query/3, records/4, report/3]).

-doc false.
start(Db, SQL) ->
    Kind = case SQL of ~"BEGIN IMMEDIATE" -> reserve; _ -> query end,
    maybe
        false ?= ets:member(Db, baton),
        {ok, [Check, Begin]} ?= request(Db, new, [execute(~"PRAGMA foreign_keys", []),
                                                 execute(SQL, [])], Kind),
        {ok, [[1]]} ?= result(Check, query),
        {ok, []} ?= result(Begin, query),
        ok
    else
        {error, busy} -> discard(Db), {error, busy};
        _ -> discard(Db), {error, unavailable}
    end.

-doc false.
finish(Db, SQL) ->
    case run(Db, finish, guarded(stmt(SQL, [])), query) of
        {ok, []} -> ok;
        _ -> {error, unavailable}
    end.

-doc false.
discard(Db) ->
    case ets:take(Db, baton) of
        [{baton, Baton}] ->
            _ = zev_libsql_http:post(Db, #{baton => Baton, requests => [#{type => close}]}, query),
            ok;
        [] -> ok
    end.

-doc false.
standalone(Db, SQL, Args) -> run(Db, single, execute(SQL, Args), query).

-doc false.
query(Db, SQL, Args) -> run(Db, continue, guarded(stmt(SQL, Args)), query).

-doc false.
records(Db, SQL, Args, Mode) ->
    Stmt = named(SQL, Args),
    case Mode of
        standalone -> run(Db, single, #{type => execute, stmt => Stmt}, query);
        _ -> run(Db, continue, guarded(Stmt), query)
    end.

-doc false.
report(Db, SQL, Args) ->
    run(Db, continue, guarded(named(SQL, Args)), report).

%% Generated queries and reports use $1, $2, ... even in SQLite. Hrana
%% requires named bindings for those slots. Schema queries use positional ?.
named(SQL, Args) ->
    Named = [#{name => <<"$", (integer_to_binary(I))/binary>>, value => encode(V)}
             || {I, V} <- lists:enumerate(Args)],
    #{sql => iolist_to_binary(SQL), named_args => Named}.

execute(SQL, Args) -> #{type => execute, stmt => stmt(SQL, Args)}.
stmt(SQL, Args) -> #{sql => iolist_to_binary(SQL), args => [encode(V) || V <- Args]}.

%% sqld can roll back the holder after five seconds of contention and
%% signal this only ONCE. Checking in a previous request is not sufficient.
guarded(Stmt) ->
    Guard = #{type => ~"not", 'cond' => #{type => is_autocommit}},
    #{type => batch, batch => #{steps => [#{condition => Guard, stmt => Stmt}]}}.

run(Db, Mode, Request, Kind) ->
    maybe
        {ok, [R]} ?= request(Db, Mode, [Request], query),
        Result = case {Mode, R} of
            {single, _} -> result(R, Kind);
            {_, #{~"response" := #{~"type" := ~"batch"}}} -> result(R, Kind);
            {_, #{~"type" := ~"error"}} -> result(R, Kind);
            _ -> {error, unavailable}
        end,
        case Result of
            {error, unavailable} -> discard(Db);
            _ -> ok
        end,
        Result
    end.

request(Db, Mode, Requests, Kind) ->
    try
        Last = Mode =:= finish orelse Mode =:= single,
        Body = case Mode of
            single -> #{};
            new -> #{};
            _ -> #{baton => ets:lookup_element(Db, baton, 2)}
        end,
        Pipeline = Requests ++ [#{type => close} || Last],
        case zev_libsql_http:post(Db, Body#{requests => Pipeline}, Kind) of
            {ok, #{~"results" := Results} = Response} when length(Results) =:= length(Pipeline) ->
                case Last of
                    false ->
                        Baton = maps:get(~"baton", Response),
                        true = is_binary(Baton) andalso byte_size(Baton) > 0,
                        ets:insert(Db, {baton, Baton}),
                        {ok, Results};
                    true ->
                        {Replies, [#{~"type" := ~"ok", ~"response" := #{~"type" := ~"close"}}]} =
                            lists:split(length(Requests), Results),
                        ets:delete(Db, baton),
                        {ok, Replies}
                end;
            {error, busy} -> {error, busy};
            _ -> throw(unavailable)
        end
    catch _:_ -> ets:delete(Db, baton), {error, unavailable}
    end.

result(Reply, Kind) ->
    try
        case Reply of
            #{~"type" := ~"ok", ~"response" := #{~"type" := ~"execute", ~"result" := R}} -> rows(R);
            #{~"type" := ~"ok", ~"response" := #{~"type" := ~"batch", ~"result" :=
                    #{~"step_results" := [R], ~"step_errors" := [E]}}} ->
                case {R, E} of
                    {null, null} -> {error, unavailable};  % skipped by the guard
                    {null, _} -> failure(E, Kind);
                    {_, null} -> rows(R)
                end;
            #{~"type" := ~"error", ~"error" := Error} -> failure(Error, Kind)
        end
    catch _:_ -> {error, unavailable}
    end.

rows(#{~"rows" := Rows, ~"cols" := Cols}) ->
    Width = length(Cols),
    {ok, [begin
        Width = length(Row),
        [decode(V) || V <- Row]
    end || Row <- Rows]}.

encode(V) -> value(zev_sqlite_dialect:encode(V)).
value(null) -> #{type => ~"null"};
value(N) when is_integer(N) -> #{type => integer, value => integer_to_binary(N)};
value(B) when is_binary(B) -> #{type => text, value => B}.

decode(#{~"type" := ~"null"}) -> null;
decode(#{~"type" := ~"integer", ~"value" := V}) when is_binary(V), byte_size(V) =< 20 ->
    binary_to_integer(V);
decode(#{~"type" := ~"text", ~"value" := V}) when is_binary(V) -> V;
decode(#{~"type" := ~"float", ~"value" := V}) when is_number(V) -> float(V);
decode(#{~"type" := ~"blob", ~"base64" := V}) -> base64:decode(V, #{padding => false}).

%% sqld 0.24.33 sends the primary code only. Match the specific SQLite
%% diagnostics, never a substring in arbitrary server text.
failure(#{~"code" := ~"SQLITE_CONSTRAINT_UNIQUE"}, _) -> {error, unique};
failure(#{~"code" := ~"SQLITE_CONSTRAINT_FOREIGNKEY"}, _) -> {error, reference};
failure(#{~"code" := ~"SQLITE_CONSTRAINT",
          ~"message" := <<"SQLite error: UNIQUE constraint failed: ", _/binary>>}, _) -> {error, unique};
failure(#{~"code" := ~"SQLITE_CONSTRAINT",
          ~"message" := ~"SQLite error: FOREIGN KEY constraint failed"}, _) -> {error, reference};
failure(#{~"code" := C}, _) when C =:= ~"SQLITE_BUSY"; C =:= ~"SQLITE_LOCKED" -> {error, busy};
failure(#{~"code" := C}, report) when C =:= ~"ARGS_INVALID"; C =:= ~"SQLITE_MISMATCH" ->
    {error, invalid_parameters};
failure(#{~"code" := ~"SQLITE_UNKNOWN", ~"message" := <<"SQLite error: no such table: ", _/binary>>}, report) ->
    {error, {sql, ~"SQLITE_UNKNOWN", ~"Missing report table"}};
failure(#{~"code" := C}, report) when C =:= ~"SQL_INPUT_ERROR"; C =:= ~"SQL_PARSE_ERROR" ->
    {error, {sql, C, ~"Invalid SQL report"}};
failure(_, _) -> {error, unavailable}.
