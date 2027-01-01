-module(zev_request_log).
-moduledoc """
OTP Logger access events with method, matched route pattern (never raw
path/query), status and microsecond duration. Logger configuration selects output.

Downstream exceptions log 500, then re-raise to the request boundary. Duration
ends at ordinary response return, excluding SSE lifetime.
""".
-compile(warn_missing_doc).
-export([middleware/0, middleware/1, format/1]).

-doc "Returns access logging middleware at Logger level `notice`; equivalent to `middleware(#{})`.".
-spec middleware() -> zev_http:middleware().
middleware() -> middleware(#{}).
-doc """
Returns access middleware; `level` defaults to `notice`.

Levels: `debug`, `info`, `notice`, `warning`, `error`, `critical`, `alert`,
`emergency`. Invalid/unknown options raise
`{invalid_option, request_log, Key, Reason}`. Install once around measured handlers.

Validates responses before logging success. Report: `event => zev_request_completed`,
`method`, `route`, `status`, `duration_us`; Logger metadata: `zev_component => access`.
""".
-spec middleware(#{level => logger:level()}) -> zev_http:middleware().
middleware(Options) ->
    zev_options:allowed(Options, [level], request_log),
    Level = maps:get(level, Options, notice),
    zev_options:require(lists:member(Level, [debug, info, notice, warning, error, critical, alert, emergency]),
        request_log, level, expected_log_level),
    fun(Ctx, Next) ->
        Start = erlang:monotonic_time(),
        Response = try
            Result = Next(Ctx),
            zev_diagnostics:stage(response_validation, undefined,
                fun() -> zev_http:validate(Result) end)
        catch Class:Reason:Stack ->
            report(Level, Ctx, 500, Start),
            erlang:raise(Class, Reason, Stack)
        end,
        report(Level, Ctx, maps:get(status, Response), Start),
        Response
    end.

report(Level, Ctx, Status, Start) ->
    Duration = erlang:convert_time_unit(erlang:monotonic_time() - Start, native, microsecond),
    Report = (zev_diagnostics:request_info(Ctx))#{event => zev_request_completed,
        status => Status, duration_us => Duration},
    logger:log(Level, Report, #{zev_component => access, report_cb => fun ?MODULE:format/1}).

-doc false.
format(#{method := Method, route := Route, status := Status, duration_us := Duration}) ->
    Path = case Route of B when is_binary(B) -> B; _ -> <<"(unmatched)">> end,
    {"~ts ~ts ~B ~.2f ms", [Method, Path, Status, Duration / 1000]}.
