-module(zev_relay_tests).
-include_lib("eunit/include/eunit.hrl").

mark_during_send_test() ->
    R0 = zev_relay:new([board, scores]),
    ?assertNot(zev_relay:ready(R0)),
    ?assertNot(zev_relay:pending(R0)),
    ?assertEqual(idle, zev_relay:take(R0)),
    {ok, R1} = zev_relay:mark(board, R0),
    ?assert(zev_relay:ready(R1)),
    {send, 1, [board], R2} = zev_relay:take(R1),
    ?assert(zev_relay:pending(R2)),
    {ok, R3} = zev_relay:mark(board, R2),
    ?assertNot(zev_relay:ready(R3)),
    idle = zev_relay:take(R3),
    {ok, R4} = zev_relay:ack(1, R3),
    ?assert(zev_relay:ready(R4)),
    {send, 2, [board], R5} = zev_relay:take(R4),
    {ok, R6} = zev_relay:ack(2, R5),
    ?assertEqual(idle, zev_relay:take(R6)),
    ?assertEqual(stale, zev_relay:ack(2, R6)).

slow_peer_test() ->
    R0 = zev_relay:new([scores, board, chat]),
    {ok, R1} = zev_relay:mark(chat, R0),
    {send, 1, [chat], R2} = zev_relay:take(R1),
    {ok, R3} = zev_relay:mark(scores, R2),
    {ok, R4} = zev_relay:mark(board, R3),
    %% Repeated marks cannot grow the backlog, even with no acknowledgement.
    lists:foreach(fun(_) ->
        {ok, R4} = zev_relay:mark(scores, R4),
        {ok, R4} = zev_relay:mark(board, R4)
    end, lists:seq(1, 10000)),
    ?assertEqual({error, unknown_topic}, zev_relay:mark(other, R4)),
    ?assertEqual(stale, zev_relay:ack(1.0, R4)),
    ?assertEqual(stale, zev_relay:ack(2, R4)),
    {ok, R5} = zev_relay:ack(1, R4),
    ?assertMatch({send, 2, [board, scores], _}, zev_relay:take(R5)),
    %% Another peer using its own copy can still send the first batch.
    ?assertMatch({send, 1, [chat], _}, zev_relay:take(R1)).

reconnect_and_timeout_test() ->
    R0 = zev_relay:new([scores, board, board]),
    {ok, R1} = zev_relay:mark(board, R0),
    {send, 1, [board], R2} = zev_relay:take(R1),
    R3 = zev_relay:resync(R2),
    ?assertNot(zev_relay:pending(R3)),
    ?assertEqual(stale, zev_relay:ack(1, R3)),
    {send, 2, [board, scores], R4} = zev_relay:take(R3),
    ?assertEqual(stale, zev_relay:ack(1, R4)),
    {ok, R5} = zev_relay:mark(scores, R4),
    {send, 3, [board, scores], R6} = zev_relay:take(zev_relay:resync(R5)),
    ?assertEqual(stale, zev_relay:ack(2, R6)),
    {ok, R7} = zev_relay:ack(3, R6),
    ?assertEqual(idle, zev_relay:take(R7)).

exact_topics_test() ->
    R0 = zev_relay:new([1]),
    ?assertEqual({error, unknown_topic}, zev_relay:mark(1.0, R0)),
    R1 = zev_relay:resync(zev_relay:new([1, 1.0, 1])),
    ?assertMatch({send, 1, [1, 1.0], _}, zev_relay:take(R1)),
    Empty = zev_relay:resync(zev_relay:new([])),
    ?assertEqual(idle, zev_relay:take(Empty)).
