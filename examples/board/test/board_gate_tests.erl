-module(board_gate_tests).
-include_lib("eunit/include/eunit.hrl").

windows_test() ->
    A = board_gate:take(alice, -5000, 2, #{}),
    B = board_gate:take(alice, -4999, 2, A),
    ?assertEqual(full, board_gate:take(alice, 4999, 2, B)),
    C = board_gate:take(bob, 4999, 2, B),
    ?assertMatch(#{alice := {15000, 1}, bob := {14999, 1}}, board_gate:take(alice, 5000, 2, C)),
    Full = maps:from_list([{I, {10000, 1}} || I <- lists:seq(1, 1024)]),
    ?assertEqual(full, board_gate:take(new, 0, 2, Full)),
    ?assertMatch(#{1 := {10000, 2}}, board_gate:take(1, 0, 2, Full)).

aggregate_test() ->
    {ok, Gate} = board_gate:start_link(2, 1),
    try
        ok = sys:log(Gate, true),
        ok = board_gate:write(~"editor"),
        full = board_gate:write(~"editor"),
        %% sys includes raw, operator-enabled debug data outside the
        %% gen_server report. Only the latter goes through format_status.
        {status, Gate, _, [_, _, _, Debug, Report]} = sys:get_status(Gate),
        ?assertNotEqual(nomatch, binary:match(term_to_binary(Debug), ~"editor")),
        ?assertEqual(nomatch, binary:match(term_to_binary(Report), ~"editor")),
        ok = gen_server:call(Gate, {reserve, native, self()}),
        full = gen_server:call(Gate, {reserve, native, self()}),
        ok = gen_server:call(Gate, {reserve, browser, self()}),
        ?assertEqual(#{limit => 2, writes => 1, socket_denials => 1, write_denials => 1,
            native => 1, sockets => 2}, board_gate:status())
    after gen_server:stop(Gate) end,
    ?assertEqual(unavailable, board_gate:write(~"editor")).
