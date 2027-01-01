-module(zev_http_logging_tests).
-include_lib("eunit/include/eunit.hrl").

diagnostics_test() ->
    Ctx = #{request => #{method => ~"GET", path => ~"/user/secret"},
        route => #{path => ~"/user/:id"}},
    ?assertEqual(#{method => ~"GET", route => ~"/user/:id"}, zev_diagnostics:request_info(Ctx)),
    ?assertMatch(#{method := ~"OTHER", route := unavailable},
        zev_diagnostics:request_info(#{request => #{method => <<255>>}, route => #{path => <<255>>}})),
    ?assertMatch({~"sse.heartbeat_ms", _}, zev_diagnostics:option_guidance(sse, heartbeat_ms, secret)),
    ?assertEqual(undefined, zev_diagnostics:option_guidance(sse, secret, secret)).

access_log_test() ->
    Log = zev_request_log:middleware(#{level => debug}),
    Reply = zev_http:text(~"hello"),
    ?assertEqual(Reply, Log(#{request => #{method => ~"GET"}}, fun(_) -> Reply end)),
    ?assertError({invalid_option, request_log, level, expected_log_level},
        zev_request_log:middleware(#{level => silent})),
    {Fmt, Args} = zev_request_log:format(#{method => ~"GET", route => unmatched,
        status => 404, duration_us => 2500}),
    ?assertEqual(~"GET (unmatched) 404 2.50 ms", iolist_to_binary(io_lib:format(Fmt, Args))).
