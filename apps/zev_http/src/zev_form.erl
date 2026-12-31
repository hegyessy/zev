-module(zev_form).
-moduledoc """
Explicit scalar conversion and redisplay for application forms.

Declare trusted binary wire names, existing attribute atoms, and scalar types.
Pass decoded fields from `zev_http:form/1` or another input boundary; this module
parses no HTTP bytes and creates no atoms. Undeclared inputs are ignored. It has
no storage or template dependencies and applies no business rules.

`cast/2,3` returns ordinary form data. Persist its `attributes` only when `errors`
is empty, then run the application's model validation as usual. Keep the same
form on failed validation or conflicting writes; replace its `errors` with model
issues when needed. `values/2` initializes a form from trusted typed attributes.
`data/2` prepares safe text, boolean selections, and field issues for rendering;
the renderer must still escape text for its output context.
""".
-compile(warn_missing_doc).
-export([cast/2, cast/3, values/2, data/2]).
-export_type([kind/0, field/0, issue/0, form/0, options/0]).

-doc "Supported scalar types; nullable fields interpret an exactly empty binary as null.".
-type kind() :: text | integer | boolean | {nullable, text | integer | boolean}.
-doc "Trusted nonempty UTF-8 wire name, existing attribute atom, and scalar type. Both names must be unique.".
-type field() :: {binary(), atom(), kind()}.
-doc "A field issue uses its attribute atom as the first path segment; root issues have an empty path.".
-type issue() :: #{path := [atom() | binary() | non_neg_integer()], code := atom()}.
-doc """
Ordinary form data. `attributes` contains successfully converted, allowed fields;
never persist it while `errors` is nonempty. `values` retains only submitted
declared entries, including malformed values, without trimming or normalization.
Missing entries stay absent. It is raw data; use `data/2` before rendering.
""".
-type form() :: #{attributes := #{atom() => term()}, values := #{binary() => term()}, errors := [issue()]}.
-doc "Only `partial` is supported, default false. True omits absent fields instead of converting them as blank. For partial-form redisplay, see `data/2`.".
-type options() :: #{partial => boolean()}.

-doc "Equivalent to `cast(Fields, Input, #{})`; see `cast/3` for conversion and error rules.".
-spec cast([field()], term()) -> form().
cast(Fields, Input) -> cast(Fields, Input, #{}).

-doc """
Converts only declared fields from a map of decoded submitted values.

For example, `cast([{~"count", count, integer}], #{~"count" => ~"007"})`
returns `#{attributes => #{count => 7}, values => #{~"count" => ~"007"}, errors => []}`.
Unknown names, including protected attributes not in the declaration, are ignored.

Text must be UTF-8 and is preserved byte for byte. Integers use ASCII decimal
digits with an optional leading minus; no plus sign, whitespace, decimal point,
or exponent is accepted. Leading zeros are allowed. Booleans accept exactly
`~"true"` and `~"false"`. Nullable types convert exactly `<<>>` to `null`;
whitespace follows the underlying scalar's rules. No trimming or Unicode
normalization occurs.

By default, an absent declared field is converted as blank: empty text, nullable
null, or an integer/boolean `invalid_type` issue. This is form completeness, not
a required-field rule. With `#{partial => true}`, absent fields produce neither
attributes nor issues. Pass the original input without padding absent entries.
The raw `values` map always contains only actually submitted declared entries.
Before redisplaying a partial edit, combine its values with stored values as
described in `data/2`; casting does not load the record's current state.

Malformed input returns issues: root `expected_map`, or field `expected_binary`,
`invalid_utf8`, or `invalid_type`. Repeated-value lists and upload maps are not
scalar values. Issues follow declaration order and use `[Attribute]` paths.
Application validation, revision checks, authorization, and conditional writes
remain explicit. Parsing and request-size limits belong to the input boundary.

Malformed/duplicate declarations and invalid options raise
`{invalid_option, form, Key, Reason}` without including supplied values.
""".
-spec cast([field()], term(), options()) -> form().
cast(Fields, Input, Options) ->
    fields(Fields),
    zev_options:allowed(Options, [partial], form),
    Partial = maps:get(partial, Options, false),
    require(is_boolean(Partial), partial, expected_boolean),
    case is_map(Input) of
        false -> #{attributes => #{}, values => #{}, errors => [#{path => [], code => expected_map}]};
        true ->
            {Attributes, Issues} = lists:foldl(fun({Wire, Attribute, Kind}, {Attrs, Errors}) ->
                case maps:find(Wire, Input) of
                    error when Partial -> {Attrs, Errors};
                    Found ->
                        Value = case Found of error -> <<>>; {ok, Raw} -> Raw end,
                        case scalar(Kind, Value) of
                            {ok, Typed} -> {Attrs#{Attribute => Typed}, Errors};
                            {error, Code} -> {Attrs, [#{path => [Attribute], code => Code} | Errors]}
                        end
                end
            end, {#{}, []}, Fields),
            #{attributes => Attributes, values => maps:with([W || {W, _, _} <- Fields], Input),
                errors => lists:reverse(Issues)}
    end.

-doc """
Initializes an error-free form from trusted typed application attributes.

Only declared, present attributes are retained. Text remains exact UTF-8;
integers and booleans become decimal and true/false binaries, and nullable null
becomes blank. Absent attributes stay absent. `values(Fields, #{})` is a new form
without submission errors; `data/2` selects false for its absent nonnullable
booleans and unset for nullable booleans.

This is display initialization, not validation of submitted input. Invalid
native attribute types raise `{invalid_option, form, attributes, Reason}`;
application model validation remains the business-rule boundary.
""".
-spec values([field()], #{atom() => term()}) -> form().
values(Fields, Attributes) ->
    fields(Fields),
    require(is_map(Attributes), attributes, expected_map),
    Display = lists:foldl(fun({Wire, Attribute, Kind}, Acc) ->
        case maps:find(Attribute, Attributes) of
            error -> Acc;
            {ok, Value} -> Acc#{Wire => display(Kind, Value)}
        end
    end, #{}, Fields),
    #{attributes => maps:with([A || {_, A, _} <- Fields], Attributes), values => Display, errors => []}.

-doc """
Prepares ordinary presentation data from a form; depends on no template engine.

Returns `#{values, selected, errors, field_errors}`. `values` contains every
declared wire name, with absent or unsafe nonbinary/invalid-UTF-8 values shown
as blank. Valid submitted UTF-8 bytes remain exact. The input form is unchanged
and still holds the original malformed values. Text is not HTML-escaped here.

`selected` is keyed by boolean wire names, each mapping the static atoms `true`,
`false`, `unset`, and `invalid` to flags. Nonnullable booleans on a new form
default to false; nullable blanks default to unset. Invalid boolean values,
including a missing complete-form boolean, select only `invalid`. Render an
explicit invalid option when that flag is true so a browser cannot silently
display its first valid choice instead. No names are turned into atoms.

An absent boolean without a field issue uses the same initial display default,
including an omitted field in a partial cast. For partial-edit redisplay, first
initialize a base with `values(Fields, StoredAttributes)`, then overlay the
partial form's `values` on the base's `values` (submitted entries win). Keep the
partial form's `attributes` and `errors` unchanged. Otherwise an omitted stored
true value would appear as the new-form default false. No stored state is loaded
implicitly. The forms guide's canonical example demonstrates this overlay.

`field_errors` maps each wire name to its original issues whose first path
segment is the corresponding attribute atom. Root issues and issues for fields
outside the declaration remain in `errors`. Replacing a form's `errors` with
model issues therefore preserves raw input and attaches business-rule failures
to the correct controls. Error messages and rendering belong to the application.
""".
-spec data([field()], form()) -> map().
data(Fields, Form) ->
    fields(Fields),
    require(is_map(Form), data, expected_form),
    Raw = maps:get(values, Form, invalid),
    Issues = maps:get(errors, Form, invalid),
    require(is_map(Raw), values, expected_map),
    require(valid_issues(Issues), errors, expected_issues),
    Errors = maps:from_list([{Wire, [Issue || Issue = #{path := [First | _]} <- Issues,
        First =:= Attribute]} || {Wire, Attribute, _} <- Fields]),
    Selected = maps:from_list([{Wire, selection(Kind, maps:find(Wire, Raw), maps:get(Wire, Errors))} ||
        {Wire, _, Kind} <- Fields, Kind =:= boolean orelse Kind =:= {nullable, boolean}]),
    #{values => maps:from_list([{Wire, safe_text(maps:get(Wire, Raw, <<>>))} || {Wire, _, _} <- Fields]),
        selected => Selected, errors => Issues, field_errors => Errors}.

fields(Fields) -> fields(Fields, #{}, #{}).
fields([], _, _) -> ok;
fields([{Wire, Attribute, Kind} | Rest], Wires, Attributes) ->
    require(is_binary(Wire) andalso byte_size(Wire) > 0 andalso utf8(Wire), fields, invalid_wire_name),
    require(is_atom(Attribute), fields, expected_attribute_atom),
    require(kind(Kind), fields, invalid_kind),
    require(not maps:is_key(Wire, Wires), fields, duplicate_wire),
    require(not maps:is_key(Attribute, Attributes), fields, duplicate_attribute),
    fields(Rest, Wires#{Wire => true}, Attributes#{Attribute => true});
fields([_ | _], _, _) -> require(false, fields, expected_field_declaration);
fields(_, _, _) -> require(false, fields, expected_list).

kind(text) -> true;
kind(integer) -> true;
kind(boolean) -> true;
kind({nullable, Kind}) -> Kind =:= text orelse Kind =:= integer orelse Kind =:= boolean;
kind(_) -> false.

scalar(Kind, Value) when is_binary(Value) ->
    case utf8(Value) of true -> convert(Kind, Value); false -> {error, invalid_utf8} end;
scalar(_, _) -> {error, expected_binary}.
convert({nullable, _}, <<>>) -> {ok, null};
convert({nullable, Kind}, Value) -> convert(Kind, Value);
convert(text, Value) -> {ok, Value};
convert(integer, Value) ->
    Digits = case Value of <<"-", Rest/binary>> -> Rest; _ -> Value end,
    case digits(Digits) of
        true -> {ok, binary_to_integer(Value)};
        false -> {error, invalid_type}
    end;
convert(boolean, ~"true") -> {ok, true};
convert(boolean, ~"false") -> {ok, false};
convert(_, _) -> {error, invalid_type}.
digits(<<>>) -> false;
digits(<<Digit, Rest/binary>>) when Digit >= $0, Digit =< $9 ->
    Rest =:= <<>> orelse digits(Rest);
digits(_) -> false.

display({nullable, _}, null) -> <<>>;
display({nullable, Kind}, Value) -> display(Kind, Value);
display(text, Value) when is_binary(Value) ->
    require(utf8(Value), attributes, invalid_utf8), Value;
display(integer, Value) when is_integer(Value) -> integer_to_binary(Value);
display(boolean, Value) when is_boolean(Value) -> atom_to_binary(Value);
display(_, _) -> require(false, attributes, invalid_type).

selection(Kind, Found, Errors) ->
    Choice = case Found of
        {ok, ~"true"} -> true;
        {ok, ~"false"} -> false;
        {ok, <<>>} when Kind =:= {nullable, boolean} -> unset;
        error when Kind =:= {nullable, boolean} -> unset;
        error when Errors =:= [] -> false;
        _ -> invalid
    end,
    #{true => Choice =:= true, false => Choice =:= false,
        unset => Choice =:= unset, invalid => Choice =:= invalid}.

safe_text(Value) when is_binary(Value) -> case utf8(Value) of true -> Value; false -> <<>> end;
safe_text(_) -> <<>>.
utf8(Value) -> unicode:characters_to_binary(Value) =:= Value.
valid_issues([]) -> true;
valid_issues([#{path := Path, code := Code} | Rest]) when is_atom(Code) ->
    valid_path(Path) andalso valid_issues(Rest);
valid_issues(_) -> false.
valid_path([]) -> true;
valid_path([Part | Rest]) when is_atom(Part); is_binary(Part); is_integer(Part), Part >= 0 -> valid_path(Rest);
valid_path(_) -> false.
require(Condition, Key, Reason) -> zev_options:require(Condition, form, Key, Reason).
