%% Read at startup. No process-wide environment mutation or implicit files.
-module(zev_env).
-moduledoc """
Startup configuration from host environment and optional files.

Read once and pass values explicitly. Host variables override supplied fallback
maps. No environment mutation or implicit dotenv reads; call `from_file/1` and
pass its map when needed.

Names are strings/binaries, at most 128 bytes: ASCII letter/underscore, then
letters/digits/underscores. Looked-up values are UTF-8 binaries up to 65536 bytes.
Host values are text. OTP supplies characters via `os:getenv/1`, so the
original host bytes may already have changed before UTF-8 encoding. Use
`secret_file/1,2` to preserve arbitrary bytes, including non-UTF-8 keys.
Fallback map values must already be UTF-8.
Errors omit values: invalid names raise `invalid_environment_name`; lookup/type
errors raise `{invalid_environment, NameBinary, Reason}`; `reveal/1` of anything
but a secret raises `invalid_secret`.
""".
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([required/1, required/2, get/2, get/3, integer/2, integer/3,
         boolean/2, boolean/3, secret/1, secret/2, secret_file/1, secret_file/2,
         reveal/1, from_file/1]).
-export_type([secret/0]).
-doc """
Secret wrapper suppressing bytes in ordinary formatted output. The closure
retains plaintext; `reveal/1` returns it. Protects against accidental disclosure,
not encryption or access control.
""".
-opaque secret() :: {zev_secret, fun(() -> binary())}.
-define(LIMIT, 65536).

-doc """
Reads a required nonempty binary without fallbacks: `required(Name, #{})`.
""".
-spec required(string() | binary()) -> binary().
required(Name) -> required(Name, #{}).
-doc """
Reads a nonempty binary; binary-keyed `Local` supplies fallbacks only when the
host variable is absent. Missing/empty values raise `required`/`empty` reasons.
""".
-spec required(string() | binary(), #{binary() => binary()}) -> binary().
required(Name, Local) ->
    case lookup(Name, Local) of
        missing -> fail(Name, required);
        <<>> -> fail(Name, empty);
        Value -> Value
    end.
-doc """
Reads a binary or binary default, preserving empty values: `get(Name, Default, #{})`.
""".
-spec get(string() | binary(), binary()) -> binary().
get(Name, Default) -> get(Name, Default, #{}).
-doc """
Reads a binary with binary default and fallback map. Host values, including empty, win; default applies only when both sources lack the name.
""".
-spec get(string() | binary(), binary(), #{binary() => binary()}) -> binary().
get(Name, Default, Local) ->
    check(is_binary(Default), Name, expected_binary_default),
    case lookup(Name, Local) of missing -> Default; Value -> Value end.
-doc """
Reads an integer with integer default, without fallbacks: `integer(Name, Default, #{})`.
""".
-spec integer(string() | binary(), integer()) -> integer().
integer(Name, Default) -> integer(Name, Default, #{}).
-doc """
Parses decimal digits with optional minus sign; whitespace, plus signs and empty
values raise `expected_integer`. Host overrides fallback map; absence uses the
integer default.
""".
-spec integer(string() | binary(), integer(), #{binary() => binary()}) -> integer().
integer(Name, Default, Local) ->
    check(is_integer(Default), Name, expected_integer_default),
    case lookup(Name, Local) of
        missing -> Default;
        Value ->
            case re:run(Value, ~B/^-?[0-9]+\z/, [{capture, none}]) of
                match -> binary_to_integer(Value);
                _ -> fail(Name, expected_integer)
            end
    end.
-doc """
Reads a boolean with boolean default, without fallbacks: `boolean(Name, Default, #{})`.
""".
-spec boolean(string() | binary(), boolean()) -> boolean().
boolean(Name, Default) -> boolean(Name, Default, #{}).
-doc """
Accepts exactly `<<"true">>`/`<<"false">>`; other values raise
`expected_true_or_false`. Host overrides fallback map; absence uses the boolean
default.
""".
-spec boolean(string() | binary(), boolean(), #{binary() => binary()}) -> boolean().
boolean(Name, Default, Local) ->
    check(is_boolean(Default), Name, expected_boolean_default),
    case lookup(Name, Local) of
        missing -> Default;
        <<"true">> -> true;
        <<"false">> -> false;
        _ -> fail(Name, expected_true_or_false)
    end.

%% A closure keeps the bytes out of ordinary ~p/~tp configuration summaries.
%% This is accidental-disclosure protection, not encryption or a trust boundary.
-doc """
Wraps a required nonempty value as `secret/0`, without fallbacks: `secret(Name, #{})`.
""".
-spec secret(string() | binary()) -> secret().
secret(Name) -> secret(Name, #{}).
-doc """
Wraps `required(Name, Local)` against accidental formatted disclosure. Reveal only at the consuming boundary.
""".
-spec secret(string() | binary(), #{binary() => binary()}) -> secret().
secret(Name, Local) -> wrap(required(Name, Local)).
-doc """
Uses a required variable as secret-file path, without fallbacks: `secret_file(Name, #{})`.
""".
-spec secret_file(string() | binary()) -> secret().
secret_file(Name) -> secret_file(Name, #{}).
-doc """
Wraps bytes from the nonempty regular file at `required(Name, Local)`, at most
65536 bytes. Preserves bytes/trailing newline; contents need not be UTF-8.
Empty files raise `empty_secret_file`; unreadable/oversized files raise
`{secret_file, Reason}`. Ownership/permission bits are not checked.
""".
-spec secret_file(string() | binary(), #{binary() => binary()}) -> secret().
secret_file(Name, Local) ->
    Path = required(Name, Local),
    case bounded_file(Path) of
        {ok, <<>>} -> fail(Name, empty_secret_file);
        {ok, Value} -> wrap(Value);
        {error, Reason} -> fail(Name, {secret_file, Reason})
    end.
wrap(Value) -> {zev_secret, fun() -> Value end}.
-doc """
Reveals plaintext from `secret/0`; keep it out of configuration summaries/diagnostics.
Any other argument, such as a plain binary or a value revealed twice, raises
`invalid_secret`. The error and its stack trace omit the argument.
""".
-spec reveal(secret()) -> binary().
reveal({zev_secret, Read}) when is_function(Read, 0) -> Read();
%% A missing clause would raise function_clause with the argument in the frame.
reveal(_) -> error(invalid_secret).

lookup(Name0, Local) ->
    Name = name(Name0),
    check(is_map(Local), Name, expected_fallback_map),
    Value = case os:getenv(binary_to_list(Name)) of
        false -> maps:get(Name, Local, missing);
        Text -> unicode:characters_to_binary(Text)
    end,
    case Value of
        missing -> missing;
        Bin when is_binary(Bin), byte_size(Bin) =< ?LIMIT ->
            case unicode:characters_to_binary(Bin) of
                Bin -> Bin;
                _ -> fail(Name, expected_utf8)
            end;
        _ -> fail(Name, invalid_or_too_large)
    end.
name(Value) when is_list(Value) ->
    try name(list_to_binary(Value)) catch error:_ -> error(invalid_environment_name) end;
name(Value) when is_binary(Value), byte_size(Value) =< 128 ->
    case re:run(Value, ~B/^[A-Za-z_][A-Za-z0-9_]*\z/, [{capture, none}]) of
        match -> Value;
        _ -> error(invalid_environment_name)
    end;
name(_) -> error(invalid_environment_name).
fail(Name, Reason) -> error({invalid_environment, name(Name), Reason}).
check(true, _, _) -> ok;
check(false, Name, Reason) -> fail(Name, Reason).

%% Returns fallback values only. The host environment always wins at lookup.
%% Deliberately no shell evaluation, substitution, escapes, or multiline values.
-doc """
Reads a regular UTF-8 file, at most 65536 bytes, into a fallback map with binary
names/values; host variables still win at lookup.

Syntax: unique `NAME=VALUE` lines; trim surrounding whitespace and remove one
matching single/double-quote pair. Ignore blank lines and trimmed lines starting
with `#`. No shell evaluation, substitution, escapes or multiline values. A
UTF-8 byte-order mark at the start of the file, as some Windows editors write,
is ignored.

File/encoding failures raise `{invalid_env_file, Reason}`; malformed/duplicate
lines raise `{invalid_env_file, {line, LineNumber}}`.
""".
-spec from_file(file:filename_all()) -> #{binary() => binary()}.
from_file(Path) ->
    case bounded_file(Path) of
        {ok, Bytes} ->
            case unicode:characters_to_binary(Bytes) of
                Bytes -> lines(binary:split(without_mark(Bytes), <<"\n">>, [global]), 1, #{});
                _ -> error({invalid_env_file, expected_utf8})
            end;
        {error, Reason} -> error({invalid_env_file, Reason})
    end.
%% Some Windows editors begin a UTF-8 file with a byte-order mark, which would
%% otherwise become part of the first name.
without_mark(<<16#EF, 16#BB, 16#BF, Rest/binary>>) -> Rest;
without_mark(Bytes) -> Bytes.
lines([], _, Acc) -> Acc;
lines([Line | Rest], N, Acc) ->
    Next = case string:trim(Line) of
        <<>> -> Acc;
        <<"#", _/binary>> -> Acc;
        Pair ->
            try
                [Key0, Value0] = binary:split(Pair, <<"=">>),
                Key = name(string:trim(Key0)),
                false = maps:is_key(Key, Acc),
                Value = unquote(string:trim(Value0)),
                Acc#{Key => Value}
            catch _:_ -> error({invalid_env_file, {line, N}}) end
    end,
    lines(Rest, N + 1, Next).
unquote(<<Quote, Tail/binary>>) when Quote =:= $'; Quote =:= $" ->
    Size = byte_size(Tail) - 1,
    <<Value:Size/binary, Quote>> = Tail,
    Value;
unquote(Value) -> Value.

bounded_file(Path) ->
    try file:read_file_info(Path) of
        {ok, #file_info{type = regular, size = Size}} when Size =< ?LIMIT -> read_file(Path);
        {ok, #file_info{type = regular}} -> {error, too_large};
        _ -> {error, unreadable}
    catch _:_ -> {error, unreadable} end.
read_file(Path) ->
    case file:open(Path, [read, binary, raw]) of
        {ok, File} ->
            try file:read(File, ?LIMIT + 1) of
                {ok, Bytes} when byte_size(Bytes) =< ?LIMIT -> {ok, Bytes};
                {ok, _} -> {error, too_large};
                eof -> {ok, <<>>};
                {error, _} -> {error, unreadable}
            after file:close(File) end;
        {error, _} -> {error, unreadable}
    end.
