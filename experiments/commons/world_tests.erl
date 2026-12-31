-module(world_tests).
-include_lib("eunit/include/eunit.hrl").

preview_test() ->
    {ok, preview} = world:mount(#{live => #{connected => false}}),
    ?assertEqual(invalid, world_map:read()),
    ?assertEqual(invalid, world_map:move(east)).

wrap_test_() ->
    {spawn, fun() ->
        {Id, 0, 0, 0, _} = world_map:join(0, 0, 0),
        ?assertEqual(invalid, world_map:join(1, 2, 3)),
        {Id, 3, 7, 0, _} = world_map:move(west),
        {Id, 15, 7, 7, _} = world_map:move(north),
        {Id, 12, 0, 7, _} = world_map:move(east),
        {Id, 0, 0, 0, _} = world_map:move(south)
    end}.

crossing_test_() -> {spawn, fun crossing/0}.

crossing() ->
    Parent = self(),
    {_, 4, 7, 2, _} = world_map:join(4, 7, 2),
    Peer = spawn_link(fun() ->
        {_, 4, 7, 2, _} = world_map:join(4, 7, 2),
        Parent ! joined,
        receive cross -> ok end,
        [begin world_map:move(east), world_map:move(west) end || _ <- lists:seq(1, 40)],
        world_map:move(east),
        Parent ! left,
        receive return -> ok end,
        world_map:move(west),
        Parent ! back,
        receive stop -> ok end
    end),
    receive joined -> ok after 2000 -> error(join) end,
    {_, 4, 7, 2, {_, 2, #{{7, 2} := 2}}} = wake(),
    Peer ! cross,
    receive left -> ok after 2000 -> error(departure) end,
    {_, 4, 7, 2, {_, 1, #{{7, 2} := 1}}} = wake(),
    ?assertMatch(#{5 := {_, 1, #{{0, 2} := 1}}}, world_map:zones()),
    Peer ! return,
    receive back -> ok after 2000 -> error(return) end,
    {_, 4, 7, 2, {_, 2, _}} = wake(),
    Peer ! stop,
    {_, 4, 7, 2, {_, 1, _}} = wake().

wake() ->
    receive world_changed -> world_map:read() after 2000 -> error(no_wakeup) end.

slow_reader_test_() ->
    {spawn, fun() ->
        world_map:join(8, 0, 0),
        %% Leave the first wakeup pending for several frames.
        [begin world_map:move(east), timer:sleep(35) end || _ <- lists:seq(1, 4)],
        {_, 8, 4, 0, _} = wake(),
        receive world_changed -> error(duplicate) after 0 -> ok end,
        world_map:move(west),
        {_, 8, 3, 0, _} = wake()
    end}.
