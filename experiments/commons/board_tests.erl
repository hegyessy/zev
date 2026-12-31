-module(board_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

permissions_test() ->
    {V, [{Id, Rev, _, _} | _]} = View = board_store:read(),
    State = #{view => View, role => reader, created => 0, notice => ~""},
    {ok, #{notice := ~"Read-only access."}} = board:handle_event(~"move",
        #{~"id" => integer_to_binary(Id), ~"rev" => Rev, ~"to" => ~"done", ~"role" => ~"editor"}, State),
    ?assertEqual(forbidden, board_store:edit(board_store, reader, {create, ~"No"})),
    ?assertEqual(invalid, board_store:edit(board_store, editor, {move, Id, Rev, ~"lost"})),
    [?assertEqual(invalid, board_store:edit(board_store, editor, {create, Bad}))
        || Bad <- [[], ~"  ", ~"one\ntwo", binary:copy(~"A", 81)]],
    ?assertEqual(V, element(1, board_store:read())).

race_and_reopen_test() ->
    File = filename:join(commons:data_dir(), "race.sqlite"),
    {ok, Pid} = board_store:start_link(board_race, File, ~"test"),
    {6, [{1, A, _, _}, {2, B, _, _} | _]} = board_store:read(board_race),
    Parent = self(),
    Workers = [spawn_link(fun() ->
        receive go -> ok end,
        Parent ! {self(), board_store:edit(board_race, editor, {move, 1, A, ~"done"})}
    end) || _ <- lists:seq(1, 32)],
    [P ! go || P <- Workers],
    Replies = [receive {P, R} -> R after 3000 -> error(timeout) end || P <- Workers],
    ?assertEqual(1, length([ok || {ok, 1} <- Replies])),
    ?assertEqual(31, length([ok || {error, conflict} <- Replies])),
    ?assertEqual({ok, 2}, board_store:edit(board_race, editor, {move, 2, B, ~"doing"})),
    {ok, 7} = board_store:edit(board_race, editor, {create, ~"  Check <sand> 🌊  "}),
    {9, [{1, _, ~"done", _}, {2, _, ~"doing", _} | _] = Rows} = View = board_store:read(board_race),
    ?assertMatch({7, _, ~"todo", ~"Check <sand> 🌊"}, lists:last(Rows)),
    ok = gen_server:stop(Pid),
    {ok, Fresh} = board_store:start_link(board_race, File, ~"test"),
    ?assertEqual(View, board_store:read(board_race)),
    ?assertEqual({error, conflict}, board_store:edit(board_race, editor, {move, 1, A, ~"todo"})),
    gen_server:stop(Fresh).

recovery_test() ->
    File = filename:join(commons:data_dir(), "recover.sqlite"),
    {ok, Pid} = board_store:start_link(board_recover, File, ~"test"),
    %% Simulate a commit with no corresponding cache update, then retire
    %% the handle. The next operation should recover, never auto-retry.
    #{db := Db} = sys:get_state(Pid),
    {ok, _} = zev_store:create(Db, board_card,
        #{title => ~"Unconfirmed", lane => ~"todo", changed => 7}),
    ok = zev_store:close(Db),
    ?assertEqual({error, unavailable}, board_store:edit(board_recover, editor, {create, ~"Retry?"})),
    {7, Rows} = board_store:read(board_recover),
    ?assertMatch({7, _, ~"todo", ~"Unconfirmed"}, lists:last(Rows)),
    Name = binary:copy(~"海", 80),
    ?assertEqual({ok, 8}, board_store:edit(board_recover, editor, {create, Name})),
    {8, Updated} = board_store:read(board_recover),
    ?assertMatch({8, _, ~"todo", Name}, lists:last(Updated)),
    gen_server:stop(Pid).

full_board_test() ->
    {ok, Pid} = board_store:start_link(board_full, ":memory:", ~"test"),
    Add = fun() -> board_store:edit(board_full, editor, {create, binary:copy(~"&", 80)}) end,
    [{ok, I} = Add() || I <- lists:seq(7, 160)],
    ?assertEqual(full, Add()),
    View = board_store:read(board_full),
    Html = board:render(#{role => editor, created => 160, notice => ~"Card added.", view => View}),
    ?assert(iolist_size(Html) < maps:get(render_bytes, zev_live_config:limits())),
    gen_server:stop(Pid).
