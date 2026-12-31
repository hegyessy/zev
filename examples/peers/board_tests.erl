-module(board_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

board_test() ->
    ?assertEqual(non_existing, code:which(zev_tracker)),
    R0 = zev_relay:new([board]),
    {ok, R1} = zev_relay:mark(board, R0),
    {send, First, [board], R2} = zev_relay:take(R1),

    %% Two more edits while the other server is rereading the board.
    {ok, R3} = zev_relay:mark(board, R2),
    {ok, R4} = zev_relay:mark(board, R3),
    ?assertEqual(idle, zev_relay:take(R4)),
    {ok, R5} = zev_relay:ack(First, R4),
    {send, Last, [board], R6} = zev_relay:take(R5),
    {ok, R7} = zev_relay:ack(Last, R6),
    ?assertEqual(idle, zev_relay:take(R7)).
