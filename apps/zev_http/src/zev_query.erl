%% Pure, bounded URL query parsing. Keys remain binaries, never atoms.
-module(zev_query).
-moduledoc """
Pure bounded URL query parsing without atoms from request input.

Pass binary bytes without leading `?`. Keys/values remain binaries; percent
escapes decode once, `+` becomes space, bare flags become empty values.
Empty pairs, as in `a=1&` or `a=1&&b=2`, are skipped.
HTML character references such as `&#77;` remain literal text.
`parse/2` selects duplicate policy and limits. Requires no server.
""".
-compile(warn_missing_doc).
-export([parse/1, parse/2, parse_form/1, parse_form/3, parse_form/4]).
-export_type([options/0, fields/0]).

-doc "Query size limits and duplicate key policy.".
-type options() :: #{max_bytes => non_neg_integer(), max_fields => non_neg_integer(),
                     duplicates => reject | list}.
-doc "Decoded fields. In list mode every key maps to its values in order.".
-type fields() :: #{binary() => binary() | [binary()]}.
-doc "A byte or field limit, a malformed field or a rejected duplicate key.".
-type failure() :: {error, too_large | too_many_fields | malformed | duplicate_key}.

-doc """
Parses with `max_bytes => 8192`, `max_fields => 128` and `duplicates => reject`.

For example, `zev_query:parse(~"q=Ada+Lovelace&flag")` returns
`{ok, #{~"q" => ~"Ada Lovelace", ~"flag" => <<>>}}`.
See `parse/2` for errors and duplicate handling.
""".
-spec parse(binary()) -> {ok, #{binary() => binary()}} | failure().
parse(Query) -> parse(Query, #{}).

-doc """
Parses binary query bytes with only these options: `max_bytes` (8192),
`max_fields` (128), both nonnegative integers; `duplicates => reject | list`
(default `reject`). Limits apply to encoded bytes/ampersand-separated fields
before decoding; empty input returns `{ok, #{}}` within its byte limit.

An empty pair, from a leading, trailing or doubled `&`, adds no key:
`a=1&`, `&a=1` and `a=1&&b=2` parse as the pairs that are there, and a bare `&`
as `{ok, #{}}`. It still counts towards `max_fields`. `=` alone is a real
pair with an empty key.

`reject` returns binary values and rejects repeated decoded keys. `list` returns
lists for every key in occurrence order. Brackets are ordinary key characters,
not nesting. Returns `{error, too_large | too_many_fields | malformed |
duplicate_key}` for byte overflow, field overflow, invalid escapes/UTF-8 or
duplicates respectively. Invalid/unknown options raise `{invalid_option, query, Key, Reason}`.
""".
-spec parse(binary(), options()) -> {ok, fields()} | failure().
parse(Query, Options) when is_binary(Query) ->
    zev_options:allowed(Options, [max_bytes, max_fields, duplicates], query),
    Bytes = zev_options:limit(Options, max_bytes, 8192, query),
    Fields = zev_options:limit(Options, max_fields, 128, query),
    Mode = maps:get(duplicates, Options, reject),
    zev_options:require(Mode =:= reject orelse Mode =:= list, query, duplicates, expected_reject_or_list),
    parse_fields(Query, Bytes, Fields, Mode).

%% Shared URL-encoding parser for zev_http:form/1,2. Unlike query flags,
%% form fields must contain '='; keep this policy out of public query options.
-doc false.
parse_form(Body) when is_binary(Body) ->
    parse_form(Body, 65536, 128).

-doc false.
parse_form(Body, Bytes, Fields) -> parse_form(Body, Bytes, Fields, #{}).

%% A map selects form mode and holds the names allowed to repeat.
-doc false.
parse_form(Body, Bytes, Fields, Lists) -> parse_fields(Body, Bytes, Fields, Lists).

parse_fields(Query, Bytes, Fields, Mode) ->
    case byte_size(Query) =< Bytes of
        false -> {error, too_large};
        true when Query =:= <<>> -> {ok, #{}};
        true ->
            case length(binary:matches(Query, <<"&">>)) + 1 =< Fields of
                false -> {error, too_many_fields};
                true -> decode(Query, Mode)
            end
    end.

decode(Query, Mode) ->
    case valid_escapes(Query) of
        true -> dissect(Query, Mode);
        false -> {error, malformed}
    end.

%% OTP tolerates an incomplete trailing escape; our public contract does not.
valid_escapes(<<"%", A, B, Rest/binary>>) -> hex(A) andalso hex(B) andalso valid_escapes(Rest);
valid_escapes(<<"%", _/binary>>) -> false;
valid_escapes(<<_, Rest/binary>>) -> valid_escapes(Rest);
valid_escapes(<<>>) -> true.
hex(C) -> (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f)
    orelse (C >= $A andalso C =< $F).

dissect(Query, Mode) ->
    %% dissect_query/1 also interprets HTML numeric character references,
    %% which changes literal UTF-8 field text after percent decoding.
    %% An empty pair (`a=1&`, `&&`) carries no field; the field limit has
    %% already counted it.
    try [field(Field) || Field <- binary:split(Query, <<"&">>, [global]), Field =/= <<>>] of
        Pairs -> collect(Pairs, Mode, #{})
    catch _:_ -> {error, malformed}
    end.

field(Field) ->
    case binary:split(Field, <<"=">>) of
        [Key] -> {component(Key), true};
        [Key, Value] -> {component(Key), component(Value)}
    end.

component(Raw) ->
    Decoded = uri_string:percent_decode(binary:replace(Raw, <<"+">>, <<" ">>, [global])),
    case is_binary(Decoded) andalso unicode:characters_to_binary(Decoded) of
        Decoded -> Decoded;
        _ -> error(invalid_utf8)
    end.

collect([], Mode, Acc) when Mode =:= list; map_size(Mode) > 0 ->
    {ok, maps:map(fun
        (_, Values) when is_list(Values) -> lists:reverse(Values);
        (_, Value) -> Value
    end, Acc)};
collect([], _, Acc) -> {ok, Acc};
collect([{Key, true} | Rest], Mode, Acc) when not is_map(Mode) ->
    collect([{Key, <<>>} | Rest], Mode, Acc);
collect([{Key, Value} | Rest], Mode, Acc) when is_binary(Key), is_binary(Value) ->
    case {Mode, maps:is_key(Key, Acc)} of
        {_, _} when Mode =:= list; is_map_key(Key, Mode) ->
            collect(Rest, Mode, Acc#{Key => [Value | maps:get(Key, Acc, [])]});
        {_, true} -> {error, duplicate_key};
        {_, false} -> collect(Rest, Mode, Acc#{Key => Value})
    end;
collect(_, _, _) -> {error, malformed}.
