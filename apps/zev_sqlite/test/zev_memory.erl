%% A deliberately small second implementation of the store contract. The
%% store process owns this private table. Snapshotting and checking a whole
%% candidate database keeps the test oracle independent of SQL.
-module(zev_memory).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(zev_store_adapter).
-export([open/1, close/1, plan/2, migrate/2, begin_tx/1, begin_snapshot/1, commit/1, rollback/1, execute/4]).

-doc false.
open(_) ->
    Db = ets:new(?MODULE, [private]),
    ets:insert(Db, {rows, #{}}),
    {ok, Db}.

-doc false.
close(Db) ->
    ets:delete(Db),
    ok.

-doc false.
plan(Db, Schemas) ->
    case ets:lookup(Db, schemas) of
        [] ->
            Tables = lists:sort([{T, Is} || _ := #{table := T, indexes := Is} <- Schemas]),
            {ok, [{create, T} || {T, _} <- Tables] ++
                 [{index, T, I} || {T, Is} <- Tables, I <- Is]};
        [{schemas, Schemas}] -> {ok, []};
        _ -> {error, unsupported}
    end.

-doc false.
migrate(Db, Schemas) ->
    maybe
        {ok, _} ?= plan(Db, Schemas),
        ets:insert(Db, {schemas, Schemas}),
        ok
    end.

-doc false.
begin_tx(Db) ->
    true = ets:insert_new(Db, {snapshot, rows(Db)}),
    ok.

-doc false.
begin_snapshot(Db) -> begin_tx(Db).

-doc false.
commit(Db) ->
    ets:delete(Db, snapshot),
    ok.

-doc false.
rollback(Db) ->
    [{snapshot, Rows}] = ets:take(Db, snapshot),
    ets:insert(Db, {rows, Rows}),
    ok.

rows(Db) -> ets:lookup_element(Db, rows, 2).

-doc false.
execute(Db, Spec, {save_all, Ops}, transaction) ->
    Before = rows(Db),
    Save = fun(Op) -> execute(Db, Spec, Op, transaction) end,
    case zev_store_adapter:map_changes(Save, Ops) of
        {error, _} = Error -> ets:insert(Db, {rows, Before}), Error;
        Success -> Success
    end;
execute(Db, #{table := Table}, Op, _Mode) ->
    Rows = rows(Db),
    Records = maps:get(Table, Rows, #{}),
    case apply_op(Db, Table, Records, Op) of
        {write, Value, Changed} ->
            Candidate = Rows#{Table => Changed},
            maybe
                ok ?= validate(ets:lookup_element(Db, schemas, 2), Candidate),
                ets:insert(Db, {rows, Candidate}),
                {ok, Value}
            end;
        Result -> Result
    end.

apply_op(Db, Table, Rows, {insert, Attrs, Revision}) ->
    Id = ets:update_counter(Db, {sequence, Table}, 1, {{sequence, Table}, 0}),
    Row = Attrs#{id => Id, revision => Revision},
    {write, Row, Rows#{Id => Row}};
apply_op(_, _, Rows, {update, Id, Expected, Patch, Revision}) ->
    case Rows of
        #{Id := #{revision := Expected} = Row} ->
            Updated = maps:merge(Row, Patch#{revision => Revision}),
            {write, Updated, Rows#{Id := Updated}};
        _ -> {error, conflict}
    end;
apply_op(_, _, Rows, {delete, Id, Expected}) ->
    case Rows of
        #{Id := #{revision := Expected}} -> {write, deleted, maps:remove(Id, Rows)};
        _ -> {error, conflict}
    end;
apply_op(Db, _, Rows, {select, Predicates, Order, Limit}) ->
    {ok, sorted(filter(rows(Db), Rows, Predicates), Order, Limit)};
apply_op(Db, _, Rows, {summary, Predicates, [{Key, _, group} | Columns], Order, Limit}) ->
    Matching = filter(rows(Db), Rows, Predicates),
    Groups = maps:groups_from_list(fun(R) -> maps:get(Key, R) end, Matching),
    Summaries = [begin
        Values = #{K => aggregate(Db, Expr, Id, Members) || {K, _, Expr} <- Columns},
        Values#{Key => Id}
    end || Id := Members <- Groups],
    {ok, sorted(Summaries, Order, Limit)}.

aggregate(_, count, _, Members) -> length(Members);
aggregate(Db, {related, Table, K}, Id, _) ->
    Parent = maps:get(Id, maps:get(Table, rows(Db), #{}), #{}),
    maps:get(K, Parent, null);
aggregate(_, {Op, Field}, _, Members) ->
    Values = [V || #{Field := V} <- Members, V =/= null],
    case {Op, Values} of
        {count, _} -> length(Values);
        {_, []} -> null;
        {min, _} -> lists:min(Values);
        {max, _} -> lists:max(Values)
    end.

filter(Tables, Rows, Predicates) ->
    [Row || _ := Row <- Rows, qualifies(Tables, Row, Predicates)].

qualifies(Tables, Row, Predicates) ->
    lists:all(fun
        ({search, Fields, Text}) when is_list(Fields) ->
            lists:any(fun(K) ->
                V = maps:get(K, Row),
                V =/= null andalso binary:match(V, Text) =/= nomatch
            end, Fields);
        ({seek, Keys, Position}) when is_list(Keys) -> not at_or_before(Row, Position, Keys);
        ({related, Mode, Local, Table, Remote, Inner}) ->
            Key = maps:get(Local, Row),
            Related = maps:get(Table, Tables, #{}),
            Exists = Key =/= null andalso lists:any(fun(Other) ->
                maps:get(Remote, Other) =:= Key andalso qualifies(Tables, Other, Inner)
            end, maps:values(Related)),
            case Mode of any -> Exists; none -> not Exists end;
        ({Field, Op, Value}) -> matches(maps:get(Field, Row), Op, Value)
    end, Predicates).

sorted(Matches, Order, Limit) ->
    Sorted = lists:sort(fun(A, B) -> at_or_before(A, B, Order) end, Matches),
    case Limit of infinity -> Sorted; _ -> lists:sublist(Sorted, Limit) end.

validate(Schemas, Rows) ->
    Checks = [{Spec, values(Field, maps:get(Table, Rows, #{}))}
        || _ := #{table := Table, fields := Fields} <- Schemas,
        Field := Spec <- Fields,
        maps:get(unique, Spec) orelse maps:is_key(references, Spec)],
    maybe
        [] ?= [unique || {#{unique := true}, Vs} <- Checks, lists:uniq(Vs) =/= Vs],
        [] ?= [reference || {#{references := Model}, Vs} <- Checks,
            Id <- Vs, not exists(Model, Id, Schemas, Rows)],
        ok
    else
        [First | _] -> {error, First}
    end.

values(Field, Records) ->
    [V || _ := #{Field := V} <- Records, V =/= null].

exists(Model, Id, Schemas, Rows) ->
    #{table := Table} = maps:get(Model, Schemas),
    maps:is_key(Id, maps:get(Table, Rows, #{})).

matches(A, eq, B) -> A =:= B;
matches(A, ne, null) -> A =/= null;
matches(null, _, _) -> false;
matches(A, ne, B) -> A =/= B;
matches(A, lt, B) -> A < B;
matches(A, lte, B) -> A =< B;
matches(A, gt, B) -> A > B;
matches(A, gte, B) -> A >= B;
matches(A, in, Values) -> lists:member(A, Values).

at_or_before(_, _, []) -> true;
at_or_before(A, B, [{Field, Direction} | Rest]) ->
    case {maps:get(Field, A), maps:get(Field, B)} of
        {Same, Same} -> at_or_before(A, B, Rest);
        {null, _} -> false;
        {_, null} -> true;
        {X, Y} when Direction =:= asc -> X < Y;
        {X, Y} -> X > Y
    end.
