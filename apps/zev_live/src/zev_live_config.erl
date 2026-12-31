%% Application-wide resource limits, validated before the live registry starts.
-module(zev_live_config).
-moduledoc false.
-compile(warn_missing_doc).
-export([limits/0]).

limits() ->
    Defaults = #{max_connections => 256, max_connections_per_session => 16,
        request_bytes => 1048576, render_bytes => 262144, output_bytes => 65536, max_fields => 256,
        field_bytes => 65536, upload_bytes => 524288, callback_timeout_ms => 5000,
        max_queue => 128, max_heap_words => 2000000},
    Overrides = application:get_env(zev_live, limits, #{}),
    case is_map(Overrides) andalso maps:fold(fun(Key, Value, Valid) ->
        Valid andalso maps:is_key(Key, Defaults) andalso is_integer(Value)
            andalso Value > 0 andalso byte_limit(Key, Value)
    end, true, Overrides) of
        true ->
            Limits = maps:merge(Defaults, Overrides),
            Limits#{frame_bytes => maps:get(render_bytes, Limits) * 6 + 65536,
                transport_timeout_ms => max(15000, maps:get(callback_timeout_ms, Limits) + 3000)};
        false -> error(invalid_live_limits)
    end.

byte_limit(request_bytes, Value) -> Value =< 16777216;
byte_limit(render_bytes, Value) -> Value =< 2097152;
byte_limit(output_bytes, Value) -> Value =< 2097152;
byte_limit(callback_timeout_ms, Value) -> Value =< 300000;
byte_limit(_, _) -> true.
