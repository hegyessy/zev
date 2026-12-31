-module(zev_model).
-moduledoc """
An ordinary module describing a table. `schema/0` returns a map with `table`,
`fields` and optionally `relationships` and `indexes`. A field is a type atom or a map
with `type`, optional `required`, `unique`, `default` and `references`.
A reference is an integer naming a row of another model. A `timestamp`
is a UTC `{{Year, Month, Day}, {Hour, Minute, Second}}` with whole seconds.
Supply the time explicitly so a preview and a save use the same value.

Use `{belongs_to, LocalKey}` to load a referenced record, or
`{has_many, OtherModel, TheirKey}` to load records referencing this one.

An index lists 1 to 32 distinct fields in lookup order. For example,
a library can index only open loans by borrower and due date.

    indexes => [#{on => [member_id, due], where => #{returned => null}}]

Omit `where` to include every row. A filter tests that all named optional
fields are null. The ordered keys may include `id`. Changing the order
of declarations is harmless. Removing or replacing an installed index
requires a separate migration.

Model and field names are trusted application code. Field and table names
use lowercase ASCII letters followed by letters, digits or underscores.
""".
-compile(warn_missing_doc).
-export([change/2, normalize/1, schemas/1, link/2, prepare/3, initial/2, check/2, valid/2]).
-export_type([change/0, value/0, row/0, unsaved/0, index/0]).
-doc "Application values. Date tuples have years 1 through 9999.".
-type value() :: binary() | integer() | boolean() | calendar:date() | calendar:datetime() | null.
-doc "A saved record with its source model and optimistic concurrency token.".
-type row() :: #{id := pos_integer(), '__meta__' := #{model := module(), revision := binary()},
                 atom() => term()}.
-doc "A new record from zev_store:new/2. It has no ID or revision.".
-type unsaved() :: #{'__meta__' := #{model := module(), state := new}, atom() => term()}.
-doc "A preview of a proposed create or edit, including invalid input.".
-type change() :: #{model := module(), original := new | row(), submitted := map(),
                    changes := map(), errors := map(), values => #{atom() => binary()}}.
-doc "A scalar value kind.".
-type kind() :: text | integer | boolean | date | timestamp.
-doc "A column declaration.".
-type field() :: kind() | #{type := kind(), required => boolean(), unique => boolean(),
                            default => value(), references => module()}.
-doc "An ordered, non-unique index, optionally restricted to rows with missing values.".
-type index() :: #{on := [atom(), ...], where => #{atom() => null}}.
-doc "Describe the persisted fields, indexes and associations available for explicit loading.".
-callback schema() -> #{table := atom(), fields := #{atom() => field()},
                        indexes => [index()],
                        relationships => #{atom() => {belongs_to, atom()} | {has_many, module(), atom()}}}.
-doc "Optional pure business rules. Receives all candidate fields after type checks, including defaults.".
-callback validate(map()) -> #{atom() => atom()}.
-doc """
Validate a transition from `new` or the original saved row to the complete
proposed fields. Runs after type checks alongside `validate/1`. Errors from
`validate_change/2` take precedence for the same field.
""".
-callback validate_change(new | row(), map()) -> #{atom() => atom()}.
-optional_callbacks([validate/1, validate_change/2]).

-doc """
Preview an insertion with a model module or a map from `zev_store:new/2`.
The new map supplies initial fields before validation and keeps `original`
set to `new`. Pass a saved row to edit it. Only submitted fields change on
edit. An explicit null clears an optional field. No database access occurs.
Pass the result to `zev_store:save/2`.
""".
-spec change(module() | unsaved() | row(), map()) -> change().
change(Model, Input) when is_atom(Model) ->
    prepare(normalize(Model), Model, Input);
change(#{'__meta__' := #{model := M}} = Row, Input) ->
    prepare(normalize(M), Row, Input).

-doc false.
initial(Model, #{fields := Fields} = Spec) ->
    Values = maps:merge(defaults(Fields), maps:get(fixed, Spec, #{})),
    Values#{'__meta__' => #{model => Model, state => new}}.

defaults(Fields) -> #{F => maps:get(default, D, null) || F := D <- Fields}.

-doc false.
prepare(Spec, #{'__meta__' := #{model := M, state := new} = Meta} = Source, Input)
        when map_size(Meta) =:= 2, not is_map_key(id, Source), not is_map_key(revision, Source) ->
    %% Keep trusted initial values in the submission for independent save-time checks.
    prepare(Spec, M, maps:merge(maps:remove('__meta__', Source), Input));
prepare(#{fields := Fields}, Source, Input) when is_map(Input) ->
    {M, Original, Base} = case Source of
        #{id := Id, '__meta__' := #{model := Model, revision := Rev} = Meta}
                when is_integer(Id), Id > 0, is_binary(Rev), not is_map_key(state, Meta) ->
            {Model, Source, maps:with(maps:keys(Fields), Source)};
        Model when is_atom(Model) ->
            {Model, new, defaults(Fields)};
        _ -> error(invalid_record)
    end,
    Candidate = maps:merge(Base, maps:with(maps:keys(Fields), Input)),
    Unknown = #{K => unknown || K := _ <- Input, not maps:is_key(K, Fields)},
    Invalid = #{K => Reason || K := D <- Fields,
        Reason <- [check(D, maps:get(K, Candidate, null))], Reason =/= ok},
    Errors = case map_size(Unknown) + map_size(Invalid) of
        0 -> validate(M, Original, Candidate);
        _ -> maps:merge(Unknown, Invalid)
    end,
    Changes = case Original of
        new -> Candidate;
        _ -> maps:filter(fun(K, V) -> maps:get(K, Base, absent) =/= V end, Candidate)
    end,
    #{model => M, original => Original, submitted => Input, changes => Changes, errors => Errors}.

validate(Model, Original, Candidate) ->
    %% A development reload may have unloaded the module since the store opened.
    {module, Model} = code:ensure_loaded(Model),
    Errors = case erlang:function_exported(Model, validate, 1) of
        true -> #{} = Model:validate(Candidate);
        false -> #{}
    end,
    case erlang:function_exported(Model, validate_change, 2) of
        true -> maps:merge(Errors, Model:validate_change(Original, Candidate));
        false -> Errors
    end.

-doc false.
check(#{required := true}, null) -> required;
check(_, null) -> ok;
check(#{references := _}, V) when is_integer(V), V =< 0 -> invalid_reference;
check(#{type := T}, V) ->
    case valid(T, V) of true -> ok; false -> invalid_type end.

-doc """
Check whether a value fits a scalar type, for example
`zev_model:valid(date, {2024,2,29})`. This excludes `null`.
Use `change/2` for field and model rules. The database checks that
referenced rows exist.
""".
-spec valid(kind(), term()) -> boolean().
valid(text, V) when is_binary(V) ->
    binary:match(V, <<0>>) =:= nomatch andalso unicode:characters_to_binary(V) =:= V;
valid(integer, V) -> is_integer(V) andalso V >= -9223372036854775808 andalso V =< 9223372036854775807;
valid(boolean, V) -> is_boolean(V);
valid(date, {Y,M,D}) when is_integer(Y), Y >= 1, Y =< 9999, is_integer(M), is_integer(D) ->
    calendar:valid_date({Y,M,D});
valid(timestamp, {Date, {H, M, S}}) ->
    valid(date, Date) andalso is_integer(H) andalso H >= 0 andalso H < 24
        andalso is_integer(M) andalso M >= 0 andalso M < 60
        andalso is_integer(S) andalso S >= 0 andalso S < 60;
valid(_, _) -> false.

-doc false.
schemas(Models) when is_list(Models), Models =/= [] ->
    Schemas = #{M => normalize(M) || M <- Models},
    Tables = [Table || _ := #{table := Table} <- Schemas],
    ensure(length(lists:usort(Tables)) =:= length(Models), duplicate_model_or_table),
    maps:foreach(fun(M, #{fields := Fields, relationships := Relations}) ->
        maps:foreach(fun
            (F, #{references := Target}) -> ensure(is_map_key(Target, Schemas), {unknown_target, M, F});
            (_, _) -> ok
        end, Fields),
        maps:foreach(fun(Name, Rel) ->
            ensure(name(Name) andalso not is_map_key(Name, Fields) andalso
                relation(Rel, Fields, Schemas, M), {invalid_relationship, M, Name})
        end, Relations)
    end, Schemas),
    Schemas.

%% Resolve both directions to the pair of keys that must match.
-doc false.
link(#{relationships := Rels, fields := Fields}, Name) ->
    case Rels of
        #{Name := {belongs_to, Field}} ->
            #{references := Target} = maps:get(Field, Fields),
            {belongs_to, Target, Field, id};
        #{Name := {has_many, Target, Field}} -> {has_many, Target, id, Field};
        _ -> undefined
    end.

relation({belongs_to, Field}, Fields, _, _) ->
    is_map_key(references, maps:get(Field, Fields, #{}));
relation({has_many, Target, Key}, _, Schemas, M) ->
    case Schemas of
        #{Target := #{fields := #{Key := #{references := M}}}} -> true;
        _ -> false
    end;
relation(_, _, _, _) -> false.

-doc false.
normalize(M) ->
    #{table := T, fields := Fields} = Spec = M:schema(),
    Relations = maps:get(relationships, Spec, #{}),
    ensure(identifier(T) andalso is_map(Fields) andalso is_map(Relations) andalso
        maps:without([table, fields, relationships, indexes], Spec) =:= #{}, {invalid_schema, M}),
    Columns = maps:map(fun field/2, Fields),
    Indexes = indexes(M, Columns, maps:get(indexes, Spec, [])),
    #{table => T, fields => Columns, relationships => Relations, indexes => Indexes}.

indexes(M, Fields, Raw) when length(Raw) >= 0 ->
    Indexes = [index(M, Fields, I) || I <- Raw],
    ensure(length(lists:usort(Indexes)) =:= length(Indexes), {duplicate_index, M}),
    Indexes;
indexes(M, _, _) -> error({invalid_indexes, M}).

index(M, Fields, #{on := Keys} = Spec) when length(Keys) >= 1, length(Keys) =< 32 ->
    Where = maps:get(where, Spec, #{}),
    Optional = #{K => null || K := #{required := false} <- Fields},
    ensure(maps:without([on, where], Spec) =:= #{} andalso
        length(lists:usort(Keys)) =:= length(Keys) andalso
        lists:all(fun(K) -> K =:= id orelse is_map_key(K, Fields) end, Keys) andalso
        is_map(Where) andalso maps:with(maps:keys(Where), Optional) =:= Where, {invalid_index, M, Spec}),
    case map_size(Where) of
        0 -> #{on => Keys};
        _ -> Spec
    end;
index(M, _, Spec) -> error({invalid_index, M, Spec}).

field(Name, T) when is_atom(T) -> field(Name, #{type => T});
field(Name, #{type := T} = Raw) ->
    D = maps:merge(#{required => false, unique => false}, Raw),
    ensure(name(Name) andalso lists:member(T, [text, integer, boolean, date, timestamp]) andalso
        is_boolean(maps:get(required, D)) andalso is_boolean(maps:get(unique, D)) andalso
        (not is_map_key(references, D) orelse T =:= integer) andalso
        maps:without([type, required, default, unique, references], D) =:= #{} andalso
        (not is_map_key(default, D) orelse check(D, maps:get(default, D)) =:= ok),
        {invalid_field, Name}),
    D;
field(Name, _) -> error({invalid_field, Name}).

name(N) -> N =/= id andalso N =/= revision andalso identifier(N).
identifier(N) -> is_atom(N) andalso re:run(atom_to_binary(N), ~S"^[a-z][a-z0-9_]*\z",
                                          [{capture, none}]) =:= match.
ensure(true, _) -> ok;
ensure(false, Reason) -> error(Reason).
