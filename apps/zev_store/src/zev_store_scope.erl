-module(zev_store_scope).
-moduledoc false.
-compile(warn_missing_doc).
-export([restrict/2, current/3, parent/3, input/2]).

%% Keep only declared models. Compile each rule into the same predicates
%% used by ordinary queries, and retain the write rule alongside them.
-doc false.
restrict({{scoped, _}, _, _}, _) -> error(invalid_scope);
restrict({Connection, Schemas, Lease} = Store, Rules) when is_map(Rules), map_size(Rules) > 0 ->
    [zev_store:schema(Store, M) || M := _ <- Rules],
    Allowed = #{M => resolve(M, Schemas, Rules, 0) || M := _ <- Rules},
    {{scoped, Connection}, Allowed, Lease};
restrict(_, _) -> error(invalid_scope).

resolve(M, Schemas, Rules, Depth) when is_map_key(M, Schemas), is_map_key(M, Rules) ->
    Spec = maps:get(M, Schemas),
    case maps:get(M, Rules) of
        Fixed when is_map(Fixed), map_size(Fixed) > 0 ->
            Fields = maps:get(fields, Spec),
            Scope = [equality(Fields, K, V) || K := V <- Fixed],
            Spec#{fixed => Fixed, scope => Scope};
        {through, Name} when Depth < 16 ->
            case zev_model:link(Spec, Name) of
                {belongs_to, Target, Key, id} ->
                    %% Removing the current rule also rejects cycles.
                    #{table := Table, scope := Scope} =
                        resolve(Target, Schemas, maps:remove(M, Rules), Depth + 1),
                    Spec#{parent => {Target, Key},
                          scope => [{related, any, Key, Table, id, Scope}]};
                _ -> error(invalid_scope)
            end;
        _ -> error(invalid_scope)
    end;
resolve(_, _, _, _) -> error(invalid_scope).

equality(Fields, K, V) when V =/= null, is_map_key(K, Fields) ->
    case zev_model:check(maps:get(K, Fields), V) of
        ok -> {K, eq, V};
        _ -> error(invalid_scope)
    end;
equality(_, _, _) -> error(invalid_scope).

-doc false.
input(#{fixed := Fixed}, Input) ->
    Candidate = maps:merge(Fixed, Input),
    case maps:with(maps:keys(Fixed), Candidate) of
        Fixed -> {ok, Candidate};
        _ -> {error, forbidden}
    end;
input(_, Input) -> {ok, Input}.

%% The revision the editor saw must still match. Never base a scoped
%% transition on fields or relationship keys supplied in the original.
-doc false.
current(Tx, #{scope := _}, #{id := Id, '__meta__' := #{model := M, revision := Rev}}) ->
    case lock(Tx, M, Id) of
        {ok, #{'__meta__' := #{revision := Rev}}} = Result -> Result;
        {ok, _} -> {error, conflict};
        Error -> Error
    end;
current(_, _, Source) -> {ok, Source}.

%% A correlated EXISTS filters the read but does not lock the ancestors.
%% Reserve each one in the same transaction, including a move's destination.
lock({_, Schemas, _} = Tx, M, Id) when is_integer(Id), Id > 0 ->
    case zev_store:get(Tx, M, Id) of
        {ok, Row} ->
            maybe
                ok ?= parent(Tx, maps:get(M, Schemas), Row),
                {ok, Row}
            end;
        not_found -> {error, conflict};
        Error -> Error
    end;
lock(_, _, _) -> {error, conflict}.

-doc false.
parent(Tx, #{parent := {Target, Key}}, Fields) when is_map_key(Key, Fields) ->
    maybe
        {ok, _} ?= lock(Tx, Target, maps:get(Key, Fields)),
        ok
    end;
parent(_, _, _) -> ok.
