%% Configuration errors identify the option, never its supplied value.
-module(zev_options).
-moduledoc false.
-compile(warn_missing_doc).
-export([allowed/3, required/3, require/4, limit/4]).

allowed(Options, Keys, Scope) when is_map(Options) ->
    case lists:sort(maps:keys(maps:without(Keys, Options))) of
        [] -> ok;
        Unknown -> error({invalid_option, Scope, options, {unknown_keys, Unknown}})
    end;
allowed(_, _, Scope) -> error({invalid_option, Scope, options, expected_map}).
required(Options, Key, Scope) when is_map(Options) ->
    case maps:find(Key, Options) of
        {ok, Value} -> Value;
        error -> error({invalid_option, Scope, Key, required})
    end;
required(_, _, Scope) -> error({invalid_option, Scope, options, expected_map}).
limit(Options, Key, Default, Scope) ->
    Value = maps:get(Key, Options, Default),
    require(is_integer(Value) andalso Value >= 0, Scope, Key, expected_nonnegative_integer),
    Value.

require(true, _, _, _) -> ok;
require(false, Scope, Key, Reason) -> error({invalid_option, Scope, Key, Reason}).
