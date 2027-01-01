-module(zev_sql).
-moduledoc """
Native reports on a store's SQL connection. The adapter owns the connection.
Use trusted application SQL and bind values separately. The caller owns the
dialect and the meaning of each result column.
""".
-compile(warn_missing_doc).
-export([select/3, execute/4, batch/4, savepoint/2, safe_addition/1, capture/1, generated/1]).

-doc """
Run a side-effect-free SQL subquery on the current transaction handle.
Only the process running the transaction may use it. Scoped stores cannot
run native SQL. An adapter without SQL support returns `{error, unsupported}`.

    zev_store:transaction(Store, fun(Tx) ->
        zev_sql:select(Tx, ~"SELECT title FROM books WHERE id = $1", [Id])
    end).

Supply a single UTF-8 query without a terminating semicolon. SQLite prepares
only the first statement. The subquery wrapper does not validate arbitrary
SQL or guarantee diagnostics for trailing text. Use `$1`,
`$2` and so on, with one value per position. Use explicit casts where
PostgreSQL cannot infer a parameter's type. Supply model scalar values
or `null`. SQLite binds by name. PostgreSQL checks each parameter against
the inferred integer, text, boolean, date or timestamp type. An argument
mismatch returns `{error, invalid_parameters}`.

Results are tuples in column order with SQL NULL as `null`. Other values
have their native driver representations. For example, SQLite returns
dates as ISO text and PostgreSQL returns date tuples. A subquery does
not guarantee output order. Sort in Erlang when order matters.

SQL errors include the database code and message in
`{error, {sql, Code, Message}}`. Keep diagnostics private. A subquery
can still call functions with side effects. Never accept SQL from users.
""".
-spec select(zev_store:store(), binary(), [zev_model:value()]) ->
    {ok, [tuple()]} | {error, term()}.
select(Tx, SQL, Params) when length(Params) =< 32766 ->
    case zev_model:valid(text, SQL) of
        false -> {error, invalid_query};
        true -> select_query(Tx, SQL, Params)
    end;
select(_, _, _) -> {error, invalid_parameters}.

select_query(Tx, SQL, Params) ->
    case lists:all(fun parameter/1, Params) of
        false -> {error, invalid_parameters};
        true ->
            %% Let the database enforce subquery syntax, including for WITH.
            Query = <<"SELECT * FROM (\n", SQL/binary, "\n) AS zev_report">>,
            zev_connection:call(Tx, {select_sql, Query, Params})
    end.

parameter(null) -> true;
parameter(V) ->
    lists:any(fun(T) -> zev_model:valid(T, V) end, [integer, text, boolean, date, timestamp]).

%% Existing rows need a value for a required field. Adding uniqueness or
%% populating a reference requires a separate, reviewed migration.
-doc false.
safe_addition(#{unique := true}) -> false;
safe_addition(#{required := Required} = Spec) ->
    case maps:get(default, Spec, null) of
        null -> not Required;
        _ -> not maps:is_key(references, Spec)
    end.

%% The connection runs one request at a time. Capture only the final
%% model SQL passed to the driver, before binding any arguments.
-doc false.
capture(Run) ->
    put({?MODULE, capture}, pending),
    try
        Result = Run(),
        case get({?MODULE, capture}) of
            pending -> {Result, undefined};
            SQL -> {Result, SQL}
        end
    after erase({?MODULE, capture}) end.

-doc false.
generated(SQL) ->
    case get({?MODULE, capture}) of
        pending ->
            Text = case iolist_size(SQL) =< 4096 of
                true -> iolist_to_binary(SQL);
                false -> too_large
            end,
            put({?MODULE, capture}, Text);
        _ -> ok
    end,
    SQL.

%% Only validated model identifiers and fixed SQL fragments enter the statement.
%% Bind in traversal order. Both drivers accept $1, $2, ... in generated SQL.
compile(Dialect, #{table := Table, fields := Fields}, Op) ->
    Columns = columns(Fields, Op),
    Keys = [K || {K, _} <- Columns],
    {Syntax, Statement} = case Dialect of
        libsql -> {sqlite, libsql_statement(Table, Keys, Op)};
        _ -> {Dialect, statement(Table, Keys, Op)}
    end,
    bind_parts(Syntax, Columns, lists:flatten(Statement)).

bind_parts(Dialect, Columns, Parts) ->
    {SQL, {_, Args}} = lists:mapfoldl(fun
        ({contains_text}, State) when Dialect =:= sqlite -> {~"instr", State};
        ({contains_text}, State) when Dialect =:= postgres -> {~"strpos", State};
        ({bind, V}, State) -> bind(V, State);
        ({in, Values}, State) -> membership(Dialect, Values, State);
        (K, State) when is_atom(K) -> {ident(Dialect, K), State};
        (Text, State) -> {Text, State}
    end, {1, []}, Parts),
    {Columns, SQL, lists:reverse(Args)}.

%% sqld parses SQL before SQLite does. Both parsers can exhaust their
%% stacks on 16 nested EXISTS clauses. Give each nested relation its own
%% query block, still correlated by the same key in the enclosing EXISTS.
%% Generated names start with an underscore, outside model identifiers.
libsql_statement(Table, Keys, Op) when element(1, Op) =:= select; element(1, Op) =:= summary ->
    {Where, Acc} = relations(element(2, Op), []),
    Filtered = setelement(2, Op, Where),
    {Query, Ctes} = case Filtered of
        {summary, _, _, _, _, Parent} ->
            {Joined, All} = relations(Parent, Acc),
            {setelement(6, Filtered, Joined), All};
        _ -> {Filtered, Acc}
    end,
    Prefix = case Ctes of
        [] -> [];
        _ -> [~"WITH ", join(lists:reverse(Ctes)), ~" "]
    end,
    [Prefix, statement(Table, Keys, Query)];
libsql_statement(Table, Keys, Op) -> statement(Table, Keys, Op).

relations(Where, Acc) -> lists:mapfoldl(fun relation/2, Acc, Where).

relation({related, Mode, Local, Table, Remote, Filters} = P, Acc) ->
    case lists:keymember(related, 1, Filters) of
        false -> {P, Acc};
        true ->
            {Inner, Earlier} = relations(Filters, Acc),
            Name = <<"_zev_rel_", (integer_to_binary(length(Earlier)))/binary>>,
            Cte = [Name, ~" AS (SELECT base.", Remote, ~" FROM ", Table,
                   ~" AS base", filters(Inner), ~")"],
            {{related, Mode, Local, Name, Remote, []}, [Cte | Earlier]}
    end;
relation(P, Acc) -> {P, Acc}.

bind(V, {N, Vs}) -> {[$$, integer_to_binary(N)], {N+1, [V | Vs]}}.

%% One PostgreSQL statement fits any number of associated IDs.
membership(postgres, Values, State) ->
    {Array, Next} = bind(Values, State),
    {[~" = ANY(", Array, ~")"], Next};
membership(sqlite, Values, State) ->
    {Slots, Next} = lists:mapfoldl(fun bind/2, State, Values),
    {[~" IN (", join(Slots), ~")"], Next}.

-doc false.
execute(Dialect, Spec, Op, Run) ->
    {Columns, SQL, Args} = compile(Dialect, Spec, Op),
    case Run(Columns, SQL, Args) of
        {ok, _} = Result when element(1, Op) =:= select; element(1, Op) =:= summary -> Result;
        {ok, []} -> {error, conflict};
        {ok, [_]} when element(1, Op) =:= delete -> {ok, deleted};
        {ok, [Row]} -> {ok, Row};
        Error -> Error
    end.

%% Only adjacent writes with identical SQL can share a prepared statement.
%% Limit groups to 500 parameter sets. Keep one savepoint across all groups.
-doc false.
batch(Dialect, Spec, Ops, Run) ->
    Compile = fun(Op) -> compile(Dialect, Spec, Op) end,
    batch(Compile, Run, Ops, 0, []).

batch(_, _, [], _, Acc) -> {ok, lists:reverse(Acc)};
batch(Compile, Run, [Op | Rest], Offset, Acc) ->
    {Columns, SQL, Args} = Compile(Op),
    {Params, Tail} = parameters(Compile, SQL, Rest, 500 - 1, [Args]),
    case Run(Columns, SQL, Params) of
        {ok, Rows} when length(Rows) =:= length(Params) ->
            batch(Compile, Run, Tail, Offset + length(Rows), lists:reverse(Rows, Acc));
        {ok, _} -> {error, unavailable};
        {error, {change, N, Reason}} -> {error, {change, Offset + N, Reason}};
        Error -> Error
    end.

parameters(Compile, SQL, [Op | Rest] = Ops, Left, Acc) when Left > 0 ->
    case Compile(Op) of
        {_, SQL, Args} -> parameters(Compile, SQL, Rest, Left - 1, [Args | Acc]);
        _ -> {lists:reverse(Acc), Ops}
    end;
parameters(_, _, Ops, _, Acc) -> {lists:reverse(Acc), Ops}.

columns(_, {delete, _, _}) -> [{id, integer}];
columns(_, {summary, _, Columns, _, _}) -> [{K, T} || {K, T, _} <- Columns];
columns(_, {summary, _, Columns, _, _, _}) -> [{K, T} || {K, T, _} <- Columns];
columns(Fields, _) ->
    [{id, integer}, {revision, text} | [{K, T} || K := #{type := T} <- Fields]].

%% SQLite can treat a double-quoted missing column as a string literal.
ident(sqlite, K) -> [$[, atom_to_binary(K), $]];
ident(postgres, K) -> [$", atom_to_binary(K), $"].

statement(Table, Keys, {insert, Attrs, Revision}) ->
    {Names, Values} = lists:unzip(maps:to_list(Attrs#{revision => Revision})),
    [~"INSERT INTO ", Table, ~" (", join(Names), ~") VALUES (", slots(Values),
     ~") RETURNING ", join(Keys)];
statement(Table, Keys, {update, Id, Expected, Patch, Revision}) ->
    Set = [[K, ~" = ", {bind, V}] || K := V <- Patch#{revision => Revision}],
    [~"UPDATE ", Table, ~" SET ", join(Set), original(Id, Expected), ~" RETURNING ", join(Keys)];
statement(Table, _, {delete, Id, Expected}) ->
    [~"DELETE FROM ", Table, original(Id, Expected), ~" RETURNING id"];
statement(Table, Keys, {select, Predicates, Order, Limit}) ->
    [~"SELECT ", join(Keys), ~" FROM ", Table, ~" AS base", filters(Predicates), sort(Order, Limit)];
statement(Table, Keys, {summary, Predicates, Columns, Order, Limit}) ->
    statement(Table, Keys, {summary, Predicates, Columns, Order, Limit, []});
statement(Table, Keys, {summary, Predicates, Columns, Order, Limit, Parent}) ->
    [{Group, _, group} | _] = Columns,
    Projection = [expression(K, E) || {K, _, E} <- Columns],
    Related = [{T, F} || {_, _, {related, T, F}} <- Columns],
    Join = case Related of
        [] -> [];
        [{Target, _} | _] ->
            %% Restrict the join, not the source groups. A hidden parent
            %% supplies nulls exactly like an absent parent.
            [~" LEFT JOIN ", Target, ~" AS parent ON parent.id = base.", Group,
             [[~" AND ", predicate(P, parent)] || P <- Parent]]
    end,
    Groups = [[~"base.", Group] | [[~"parent.", F] || {_, F} <- Related]],
    %% ORDER BY positions keep application result names out of SQL entirely.
    Positions = #{K => I || {I, K} <- lists:enumerate(Keys)},
    Sort = [{integer_to_binary(maps:get(K, Positions)), D} || {K, D} <- Order],
    [~"SELECT ", join(Projection), ~" FROM ", Table, ~" AS base", Join, filters(Predicates),
     ~" GROUP BY ", join(Groups), sort(Sort, Limit)].

expression(K, group) -> [~"base.", K];
expression(_, {related, _, Field}) -> [~"parent.", Field];
expression(_, count) -> ~"COUNT(*)";
expression(_, {count, Field}) -> [~"COUNT(base.", Field, ~")"];
expression(_, {min, Field}) -> [~"MIN(base.", Field, ~")"];
expression(_, {max, Field}) -> [~"MAX(base.", Field, ~")"].

filters([]) -> [];
filters(Predicates) ->
    [~" WHERE ", lists:join(~" AND ", [predicate(P, 0) || P <- Predicates])].

sort(Order, Limit) ->
    Sort = [[K, direction(D)] || {K, D} <- Order],
    Bound = case Limit of infinity -> []; _ -> [~" LIMIT ", {bind, Limit}] end,
    [~" ORDER BY ", join(Sort), Bound].

original(Id, Expected) ->
    [~" WHERE id = ", {bind, Id}, ~" AND revision = ", {bind, Expected}].

join(Items) -> lists:join(~", ", Items).
slots(Values) -> join([{bind, V} || V <- Values]).

%% A distinct alias at each level keeps self-references correlated.
scope(0) -> ~"base.";
scope(parent) -> ~"parent.";
scope(N) -> [~"r", integer_to_binary(N), ~"."].

predicate({related, Mode, Local, Table, Remote, Filters}, Depth) ->
    Child = case Depth of parent -> 1; _ -> Depth + 1 end,
    Test = case Mode of any -> ~"EXISTS"; none -> ~"NOT EXISTS" end,
    [Test, ~" (SELECT 1 FROM ", Table, ~" AS r", integer_to_binary(Child),
     ~" WHERE ", scope(Child), Remote, ~" = ", scope(Depth), Local,
     [[~" AND ", predicate(P, Child)] || P <- Filters], ~")"];
predicate({search, Keys, Text}, Depth) when is_list(Keys) ->
    Tests = [[{contains_text}, ~"(", scope(Depth), K, ~", ", {bind, Text}, ~") > 0"] || K <- Keys],
    [~"(", lists:join(~" OR ", Tests), ~")"];
predicate({seek, Order, Position}, _) when is_list(Order) -> seek(Order, Position);
predicate({K, Op, V}, Depth) -> compare([scope(Depth), K], Op, V).

compare(Name, eq, null) -> [Name, ~" IS NULL"];
compare(Name, ne, null) -> [Name, ~" IS NOT NULL"];
%% `IN ()` is not standard SQL. State the outcome instead: no row is a
%% member of an empty list. Nothing is bound.
compare(_, in, []) -> ~"1 = 0";
compare(Name, in, Values) -> [Name, {in, Values}];
compare(Name, Op, Value) -> [Name, comparison(Op), {bind, Value}].

%% NULL sorts last in either direction. On a tie, compare the remaining
%% keys. The primary key is unique, so no later key can break a tie on ID.
seek([{id, D} | _], #{id := Id}) ->
    [id, beyond(D), {bind, Id}];
seek([{K, D} | Rest], Position) ->
    Tail = seek(Rest, Position),
    case maps:get(K, Position) of
        null -> [~"(", K, ~" IS NULL AND ", Tail, ~")"];
        V -> [~"(", K, beyond(D), {bind, V}, ~" OR ", K, ~" IS NULL OR (",
              K, ~" = ", {bind, V}, ~" AND ", Tail, ~"))"]
    end.

beyond(asc) -> ~" > ";
beyond(desc) -> ~" < ".

comparison(eq) -> ~" = ";
comparison(ne) -> ~" <> ";
comparison(lt) -> ~" < ";
comparison(lte) -> ~" <= ";
comparison(gt) -> ~" > ";
comparison(gte) -> ~" >= ".

direction(asc) -> ~" ASC NULLS LAST";
direction(desc) -> ~" DESC NULLS LAST".

%% A caller may handle an error and commit the surrounding transaction.
%% If cleanup itself fails the connection can no longer be trusted.
-doc false.
savepoint(Command, Run) ->
    maybe
        ok ?= Command("SAVEPOINT zev_operation"),
        Result = Run(),
        ok ?= case Result of
            {error, _} -> Command("ROLLBACK TO SAVEPOINT zev_operation");
            {ok, _} -> ok
        end,
        ok ?= Command("RELEASE SAVEPOINT zev_operation"),
        Result
    else
        _ -> {error, unavailable}
    end.
