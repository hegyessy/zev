-module(zev_store_query).
-moduledoc false.
-compile(warn_missing_doc).
-export([compile/3, page/4, summary/3]).

%% PostgreSQL returns at most 1664 columns and SQLite 2000. A summary has
%% one for the grouping key and one for each selected value.
-define(MAX_COLUMNS, 1664).

-doc false.
compile(#{fields := Fields} = Spec, Schemas, Query) when is_map(Query) ->
    Order = maps:get(order_by, Query, []),
    Limit = maps:get(limit, Query, infinity),
    Include = maps:get(include, Query, []),
    maybe
        true ?= maps:without([where, search, order_by, limit, include], Query) =:= #{},
        true ?= Limit =:= infinity orelse (zev_model:valid(integer, Limit) andalso Limit > 0),
        true ?= valid_list(fun(K) -> allowed_link(Spec, Schemas, K) end, Include),
        true ?= valid_order(Fields#{id => #{}}, Order),
        {ok, Conditions} ?= filters(Spec, Schemas, maps:get(where, Query, []), 0),
        {ok, Where} ?= search(maps:find(search, Query), Fields, Conditions),
        true ?= fits(Where, bound(Limit)),
        {ok, {select, Where, stable(id, Order), Limit}, lists:uniq(Include)}
    else
        _ -> {error, invalid_query}
    end;
compile(_, _, _) -> {error, invalid_query}.

allowed_link(Spec, Schemas, Name) ->
    case zev_model:link(Spec, Name) of
        {_, Target, _, _} -> is_map_key(Target, Schemas);
        undefined -> false
    end.

bound(infinity) -> 0;
bound(_) -> 1.

search(error, _, Where) -> {ok, Where};
search({ok, #{fields := [_|_] = Keys, text := Text} = Search}, Fields, Where)
        when map_size(Search) =:= 2 ->
    IsText = fun(K) -> is_map_key(K, Fields) andalso map_get(type, map_get(K, Fields)) =:= text end,
    case valid_list(IsText, Keys) andalso zev_model:valid(text, Text) of
        true when Text =:= <<>> -> {ok, Where};
        true -> {ok, [{search, lists:uniq(Keys), Text} | Where]};
        false -> invalid
    end;
search(_, _, _) -> invalid.

filters(Spec, Schemas, Map, Depth) when is_map(Map) ->
    filters(Spec, Schemas, [{K, eq, V} || K := V <- Map], Depth);
filters(#{fields := Fields} = Spec, Schemas, Conditions, Depth) ->
    Types = Fields#{id => #{type => integer}},
    predicates(Conditions, Spec#{fields := Types}, Schemas, Depth, []).

%% Put each model's restrictions inside its own EXISTS or NOT EXISTS.
%% A through rule adds levels to the caller's relationship path.
predicates([], Spec, _, Depth, Acc) ->
    Scope = maps:get(scope, Spec, []),
    maybe
        true ?= within_depth(Scope, Depth),
        {ok, lists:reverse(Acc, Scope)}
    end;
predicates([{Name, Mode, Inner} | Rest], Spec, Schemas, Depth, Acc)
        when Mode =:= any; Mode =:= none ->
    maybe
        %% Deep subqueries can exhaust the SQLite driver's native stack.
        true ?= Depth < 16,
        {_, Target, Local, Remote} ?= zev_model:link(Spec, Name),
        #{table := Table} = Related ?= maps:get(Target, Schemas, invalid),
        {ok, Conditions} ?= filters(Related, Schemas, Inner, Depth + 1),
        Test = {related, Mode, Local, Table, Remote, Conditions},
        predicates(Rest, Spec, Schemas, Depth, [Test | Acc])
    end;
predicates([P | Rest], #{fields := Types} = Spec, Schemas, Depth, Acc) ->
    case predicate(Types, P) of
        true -> predicates(Rest, Spec, Schemas, Depth, [P | Acc]);
        false -> invalid
    end;
predicates(_, _, _, _, _) -> invalid.

within_depth(Conditions, Depth) ->
    lists:all(fun
        ({related, _, _, _, _, Inner}) -> Depth < 16 andalso within_depth(Inner, Depth + 1);
        (_) -> true
    end, Conditions).

stable(Key, Order) ->
    case lists:keymember(Key, 1, Order) of
        true -> Order;
        false -> Order ++ [{Key, asc}]
    end.

%% The grouping key uniquely identifies each output row. A related field
%% can only come from the single parent referenced by that key.
-doc false.
summary(#{fields := Fields} = Spec, Schemas,
        #{group_by := Group, select := Select} = Query)
        when is_map(Select), map_size(Select) > 0, map_size(Select) < ?MAX_COLUMNS,
             not is_map_key(Group, Select), not is_map_key(include, Query) ->
    Types = Fields#{id => #{type => integer}},
    Order = maps:get(order_by, Query, []),
    Filter = maps:without([group_by, select, order_by], Query),
    maybe
        #{type := Type} ?= maps:get(Group, Types, invalid),
        {ok, {select, Where, _, Limit}, []} ?= compile(Spec, Schemas, Filter),
        true ?= valid_order(Select#{Group => group}, Order),
        Columns = [column(K, Expr, Types, {Group, Spec, Schemas})
                   || K := Expr <- maps:iterator(Select, ordered)],
        false ?= lists:member(invalid, Columns),
        Op = {summary, Where, [{Group, Type, group} | Columns], stable(Group, Order), Limit},
        Scope = parent_scope(Group, Fields, Columns, Schemas),
        true ?= Scope =:= [] orelse (within_depth(Scope, 0) andalso fits(Scope ++ Where, bound(Limit))),
        case Scope of
            [] -> {ok, Op};
            _ -> {ok, erlang:append_element(Op, Scope)}
        end
    else
        _ -> {error, invalid_query}
    end;
summary(_, _, _) -> {error, invalid_query}.

%% All related columns share the same foreign key and therefore one join.
parent_scope(Group, Fields, Columns, Schemas) ->
    case [T || {_, _, {related, T, _}} <- Columns] of
        [] -> [];
        _ ->
            #{Group := #{references := Target}} = Fields,
            maps:get(scope, maps:get(Target, Schemas), [])
    end.

column(K, _, _, _) when not is_atom(K); K =:= '__meta__' -> invalid;
column(K, count, _, _) -> {K, integer, count};
column(K, {count, F} = Expr, Types, _) when is_map_key(F, Types) ->
    {K, integer, Expr};
column(K, {Op, F} = Expr, Types, _) when Op =:= min; Op =:= max ->
    case maps:find(F, Types) of
        {ok, #{type := T}} when T =/= boolean -> {K, T, Expr};
        _ -> invalid
    end;
column(K, {related, Name, F}, _, {Group, Spec, Schemas}) ->
    maybe
        {belongs_to, M, Group, id} ?= zev_model:link(Spec, Name),
        #{table := Table, fields := Target} ?= maps:get(M, Schemas, invalid),
        #{type := T} ?= maps:get(F, Target#{id => #{type => integer}}, invalid),
        {K, T, {related, Table, F}}
    else
        _ -> invalid
    end;
column(_, _, _, _) -> invalid.

%% Read one extra row to determine whether a continuation is needed.
-doc false.
page(#{fields := Fields} = Spec, Schemas, Query, Position) ->
    maybe
        {ok, {select, Where, Order, Limit}, Include} ?= compile(Spec, Schemas, Query),
        true ?= is_integer(Limit) andalso zev_model:valid(integer, Limit + 1),
        true ?= fits_page(Where, Order),
        {ok, Predicates} ?= seek(Position, Fields, Order, Where),
        {ok, {select, Predicates, Order, Limit + 1}, Include}
    else
        _ -> {error, invalid_query}
    end.

%% Reserve enough parameters for every page before issuing the first.
%% Each non-null sort key needs two bound values and a null comparison.
%% The ID needs one comparison and the limit needs only a parameter.
fits_page(Where, Order) ->
    {Keys, _} = lists:splitwith(fun({K, _}) -> K =/= id end, Order),
    fits(Where, 2 * length(Keys) + 2, 3 * length(Keys) + 1).

%% The parameter count alone cannot bound the depth of a chain of ANDs.
%% Count comparisons across the entire query, including scopes and searches.
fits(Where, Extra) -> fits(Where, Extra, 0).
fits(Where, Extra, Reserved) ->
    remaining(Where, 128 - Reserved) >= 0 andalso
        lists:sum([parameters(P) || P <- Where]) + Extra =< 32766.

remaining(_, Left) when Left < 0 -> -1;
remaining([], Left) -> Left;
remaining([{related, _, _, _, _, Inner} | Rest], Left) ->
    remaining(Rest, remaining(Inner, Left - 1));
remaining([{search, Keys, _} | Rest], Left) when is_list(Keys) ->
    remaining(Rest, Left - length(Keys));
remaining([_ | Rest], Left) -> remaining(Rest, Left - 1).

parameters({related, _, _, _, _, Inner}) -> lists:sum([parameters(P) || P <- Inner]);
parameters({search, Keys, _}) when is_list(Keys) -> length(Keys);
parameters({_, in, Values}) -> length(Values);
parameters({_, _, null}) -> 0;
parameters(_) -> 1.

seek(first, _, _, Where) -> {ok, Where};
seek(#{id := Id} = Position, Fields, Order, Where) when map_size(Position) =:= length(Order) ->
    Valid = fun
        ({id, _}) -> zev_model:valid(integer, Id) andalso Id > 0;
        ({K, _}) ->
            #{type := Type, required := Required} = maps:get(K, Fields),
            case maps:find(K, Position) of
                {ok, null} -> not Required;
                {ok, Value} -> zev_model:valid(Type, Value);
                error -> false
            end
    end,
    case lists:all(Valid, Order) of
        true -> {ok, [{seek, Order, Position} | Where]};
        false -> {error, invalid_query}
    end;
seek(_, _, _, _) -> {error, invalid_query}.

valid_list(_, []) -> true;
valid_list(Check, [V | Rest]) -> Check(V) andalso valid_list(Check, Rest);
valid_list(_, _) -> false.

valid_order(_, []) -> true;
valid_order(Types, [{K, Dir} | Rest]) when is_map_key(K, Types), Dir =:= asc orelse Dir =:= desc ->
    valid_order(maps:remove(K, Types), Rest);
valid_order(_, _) -> false.

predicate(Types, {K, Op, Value}) when is_map_key(K, Types) ->
    #{K := #{type := Type}} = Types,
    case {Op, Value} of
        {eq, null} -> true;
        {ne, null} -> true;
        %% An application can compute an empty list. It matches no row.
        {in, Vs} -> valid_list(fun(V) -> zev_model:valid(Type, V) end, Vs);
        _ -> lists:member(Op, [eq, ne, lt, lte, gt, gte]) andalso zev_model:valid(Type, Value)
    end;
predicate(_, _) -> false.
