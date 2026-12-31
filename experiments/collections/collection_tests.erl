-module(collection_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

%% The temporary control module in run.py always uses the list comprehension.
%% Include edits outside the Commons UI, empty lanes and both audiences.
board_test() ->
    Cards = [{N, ~"A", ~"todo", ~"Camp 🌊 <article>"} || N <- lists:seq(1, 40)],
    [One, Two | Rest] = Cards,
    Added = [{41, ~"A", ~"done", ~"Ridge"} | Cards],
    Updated = [setelement(4, One, ~"Changed"), Two | Rest],
    Moved = [setelement(3, Two, ~"doing"), One | Rest],
    Changed = [setelement(2, C, ~"B") || C <- Cards],
    [begin
        State = #{view => {5, Rows}, role => Role, notice => ~"", created => 0},
        Expected = iolist_to_binary(plain_board:render(State)),
        Actual = iolist_to_binary(board:render(State)),
        ?assertEqual(Expected, Actual),
        ?assertEqual(nomatch, binary:match(Actual, ~"<article>")),
        ?assertEqual(Role =:= editor andalso Rows =/= [],
            binary:match(Actual, ~B/id="move-/) =/= nomatch)
    end || Role <- [reader, editor],
        Rows <- [[], [One], Cards, Added, Updated, Moved, Rest, lists:reverse(Cards), Changed]].
