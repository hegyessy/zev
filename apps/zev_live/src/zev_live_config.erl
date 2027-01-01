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
    zev_options:allowed(Overrides, [max_anonymous_connections | maps:keys(Defaults)], live_limits),
    maps:foreach(fun(Key, Value) ->
        zev_options:require(is_integer(Value) andalso Value > 0, live_limits, Key, expected_positive_integer),
        case ceiling(Key) of
            infinity -> ok;
            Upper -> zev_options:require(Value =< Upper, live_limits, Key, {maximum, Upper})
        end
    end, Overrides),
    Limits = maps:merge(Defaults, Overrides),
    Max = maps:get(max_connections, Limits),
    Anonymous = maps:get(max_anonymous_connections, Limits, Max - Max div 8),
    zev_options:require(Anonymous =< Max, live_limits, max_anonymous_connections, exceeds_max_connections),
    Limits#{max_anonymous_connections => Anonymous, frame_bytes => maps:get(render_bytes, Limits) * 6 + 65536,
        transport_timeout_ms => max(15000, maps:get(callback_timeout_ms, Limits) + 3000)}.

ceiling(request_bytes) -> 16777216;
ceiling(render_bytes) -> 2097152;
ceiling(output_bytes) -> 2097152;
ceiling(callback_timeout_ms) -> 300000;
ceiling(_) -> infinity.
