-module(zev_sse_unit_tests).
-include_lib("eunit/include/eunit.hrl").

framing_test() ->
    ?assertEqual(<<"id: v1\nevent: card\ndata: one\ndata: two\ndata: three\n\n">>,
        zev_sse:encode(#{id => <<"v1">>, event => <<"card">>, data => <<"one\r\ntwo\rthree">>}, 100)),
    lists:foreach(fun(Event) ->
        ?assertException(error, _, zev_sse:encode(Event, 100))
    end, [#{id => <<"injected\nevent: bad">>, event => <<"card">>, data => <<>>},
        #{id => <<0>>, event => <<"card">>, data => <<>>},
        #{id => <<"1">>, event => <<"card">>, data => <<255>>},
        #{id => <<"1">>, event => <<"card">>, data => binary:copy(<<"a">>, 101)}]).

configurable_large_frames_test() ->
    Limit = 1048576,
    #{stream := #{max_event_bytes := Limit, work_timeout_ms := 12000}} =
        zev_sse:response([large], fun() -> close end,
            #{max_event_bytes => Limit, work_timeout_ms => 12000}),
    Data = binary:copy(~"x", 100000),
    Frame = zev_sse:encode(#{id => ~"1", event => ~"large", data => Data}, Limit),
    ?assert(byte_size(Frame) > 65536),
    ?assertException(error, _, zev_sse:response([large], fun() -> close end,
        #{max_event_bytes => 16777217})),
    ?assertException(error, _, zev_sse:response([large], fun() -> close end,
        #{work_timeout_ms => 0})).

stream_validation_test() ->
    Response = zev_sse:response([topic], fun() -> close end),
    lists:foreach(fun(R) -> ?assertException(error, _, zev_http:validate(R)) end,
        [Response#{status => 204}, Response#{body => <<"body">>},
         Response#{headers => #{<<"content-type">> => <<"text/html">>}}]),
    ?assertException(error, _, zev_sse:response([], fun() -> close end)),
    ?assertError({invalid_option, sse, heartbeat_ms, {expected_range, 1, 10000}},
        zev_sse:response([topic], fun() -> close end, #{heartbeat_ms => 0})),
    _ = zev_sse:response([topic], fun() -> close end, #{unauthorized => denial()}),
    lists:foreach(fun(Event) ->
        ?assertError({invalid_option, sse, unauthorized, invalid_event},
            zev_sse:response([topic], fun() -> close end, #{unauthorized => Event, max_event_bytes => 100}))
    end, [#{event => ~"denied", data => <<>>},
        (denial())#{event => ~"denied\ninjected"},
        (denial())#{data => binary:copy(~"x", 100)}, false]).

denial() -> #{id => ~"denied", event => ~"denied", data => ~"clear"}.
