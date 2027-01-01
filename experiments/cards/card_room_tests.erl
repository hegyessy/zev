-module(card_room_tests).
-include_lib("eunit/include/eunit.hrl").

limits_test() ->
    [A, B, C] = [card_room:call({watch, session}) || _ <- lists:seq(1,3)],
    Send = fun(Key, Message) -> card_room:call({upload, Key, session, Message}) end,
    Start = fun(Key) ->
        {ok, #{id := Token}} = Send(Key, {start, 3, ~"txt"}),
        Token
    end,
    {ok, MiB} = application:get_env(cards, max_mib),
    ?assertEqual(invalid, Send(A, {start, MiB * 1048576 + 1, ~"txt"})),
    ?assertEqual(invalid, Send(A, {start, 0, ~"txt"})),
    First = Start(A),
    Second = Start(B),
    ?assertEqual(busy, Send(C, {start, 3, ~"txt"})),
    ?assertEqual(denied, card_room:call({upload, A, other, {First, cancel}})),
    ?assertEqual(invalid, Send(B, {First, cancel})),
    ?assertEqual(invalid, Send(A, {First, {chunk, 1, ~"abc"}})),
    ?assertEqual(invalid, Send(B, {Second, {chunk, 0, ~"long"}})),
    #{pending := 0} = card_room:call(status),
    Id = Start(A),
    whereis(card_room) ! {expire, A, First},
    {ok, #{received := 3}} = Send(A, {Id, {chunk, 0, ~"abc"}}),
    ?assertEqual(denied, Send(A, {Id, {finish, fun() -> false end}})),
    ?assertEqual(invalid, Send(A, {Id, {finish, fun() -> true end}})),
    Expiring = Start(B),
    whereis(card_room) ! {expire, B, Expiring},
    #{pending := 0, version := 0} = card_room:call(status).

formats_test() ->
    Key = card_room:call({watch, session}),
    Send = fun(M) -> card_room:call({upload, Key, session, M}) end,
    Commit = {finish, fun() -> true end},
    {ok, #{id := Id}} = Send({start, 262146, ~"txt"}),
    Block = <<(binary:copy(~"a",262143))/binary,226>>,
    {ok, _} = Send({Id, {chunk, 0, Block}}),
    {ok, _} = Send({Id, {chunk, 262144, <<130,172>>}}),
    {ok, _} = Send({Id, Commit}),
    #{download := V} = card_room:call(view),
    ?assertEqual(invalid, Send({Id, Commit})),
    ?assertEqual({ok, <<130,172>>}, card_room:call({read, V, 262144})),
    lists:foreach(fun({Kind, Data}) ->
        {ok, #{id := Token}} = Send({start, byte_size(Data), Kind}),
        {ok, _} = Send({Token, {chunk, 0, Data}}),
        {ok, _} = Send({Token, Commit}),
        ?assertEqual(stale, card_room:call({read, V, 0}))
    end, [{~"pdf", ~"%PDF-1.7"}, {~"jpg", <<255,216,255,0>>}, {~"png", <<137,"PNG",13,10,26,10>>}]),
    {ok, #{id := Bad}} = Send({start, 3, ~"pdf"}),
    ?assertEqual(invalid, Send({Bad, {chunk, 0, ~"bad"}})),
    #{pending := 0, staged := 0} = card_room:call(status).
