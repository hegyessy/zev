-module(cluster_board_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

%% A subscription lives for the calling process's lifetime.
reader_test_() -> {spawn, fun reader/0}.

temp_file() ->
    filename:join(os:getenv("TMPDIR", "/tmp"),
        "cluster-" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(12))) ++ ".sqlite").

reader() ->
    File = temp_file(),
    %% Give the writer its own local topic so only the reader can wake us.
    {ok, Writer} = board_store:start_link(test_writer, File, ~"test"),
    try
        {ok, Reader} = cluster_board:start_link(reader, File),
        try exercise_reader() after gen_server:stop(Reader) end
    after
        gen_server:stop(Writer),
        ok = file:delete(File)
    end.

exercise_reader() ->
    {ok, Signal, _} = zev_events:subscribe([board_store]),
    {V, [{Id, Rev, _, _} | _]} = Initial = board_store:read(test_writer),
    ?assertEqual(Initial, cluster_board:read()),
    ok = cluster_board:refresh(V + 99),
    ?assertEqual(V, cluster_board:version()),
    ?assertNot(receive zev_events_changed -> true after 0 -> false end),

    {ok, Id} = board_store:edit(test_writer, editor, {move, Id, Rev, ~"done"}),
    {ok, _} = board_store:edit(test_writer, editor, {create, ~"Pack maps"}),
    ?assertEqual(Initial, cluster_board:read()),
    %% The first hint already covers both commits. The late one costs no read.
    ok = cluster_board:refresh(V + 1),
    expect_current(Signal),
    ok = cluster_board:refresh(V + 2),
    ok = cluster_board:refresh(V + 1),
    ?assertMatch(#{reads := 3, updates := 1, ignored := 2}, cluster_board:stats()),
    ?assertNot(receive zev_events_changed -> true after 0 -> false end),

    {ok, _} = board_store:edit(test_writer, editor, {create, ~"Unload canoes"}),
    ok = cluster_board:refresh(force),
    expect_current(Signal),
    ok = cluster_board:refresh(force),
    ?assertEqual(V + 3, cluster_board:version()),
    ok = zev_events:replace(Signal, [elsewhere]),
    {ok, _} = board_store:edit(test_writer, editor, {create, ~"Return keys"}),
    ok = cluster_board:refresh(V + 4),
    %% A call from the same process waits behind handle_continue(publish).
    ?assertEqual(V + 4, cluster_board:version()),
    ?assertNot(receive zev_events_changed -> true after 0 -> false end),
    ok = zev_events:replace(Signal, [board_store]),
    {ok, _} = board_store:edit(test_writer, editor, {create, ~"Go home"}),
    ok = cluster_board:refresh(V + 5),
    expect_current(Signal),
    ?assertNot(receive zev_events_changed -> true after 0 -> false end).

expect_current(Signal) ->
    receive zev_events_changed -> ok = zev_events:acknowledge(Signal)
    after 1000 -> error(missing_invalidation)
    end,
    ?assertEqual(board_store:read(test_writer), cluster_board:read()).

writer_test_() -> {spawn, fun writer/0}.

writer() ->
    File = temp_file(),
    {ok, Writer} = cluster_board:start_link(writer, File),
    try
        Initial = {6, [{Id, Rev, _, _} | _]} = board_store:read(),
        ?assertEqual(Initial, cluster_board:read()),
        ?assertError(badarg, ets:insert(board_store, {view, bogus})),
        ok = zev_metrics:attach(),
        %% Freeze the relay. Immediate visibility cannot depend on its mailbox.
        ok = sys:suspend(Writer),
        try
            ?assertEqual({ok, Id}, board_store:edit(board_store, editor, {move, Id, Rev, ~"doing"})),
            Committed = cluster_board:read(),
            ?assertMatch({7, [{Id, _, ~"doing", _} | _]}, Committed),
            ?assertEqual({error, conflict}, board_store:edit(board_store, editor, {move, Id, Rev, ~"done"})),
            ?assertEqual(forbidden, board_store:edit(board_store, reader, {create, ~"Denied"})),
            ?assertEqual(Committed, cluster_board:read())
        after sys:resume(Writer) end,
        %% Queue six valid commands before the first can complete. One more
        %% call after the replies waits behind the owner's publication marker.
        ok = sys:suspend(board_store),
        Requests = try
            [gen_server:send_request(board_store, {edit, editor, {create, ~"Task"}})
                || _ <- lists:seq(1,6)]
        after sys:resume(board_store) end,
        [?assertMatch({reply, {ok, _}}, gen_server:receive_response(R, 1000)) || R <- Requests],
        {13, _} = Latest = board_store:read(),
        ?assertEqual(Latest, cluster_board:read()),
        ?assertMatch(#{publications := 2}, zev_metrics:snapshot()),
        ok = zev_metrics:detach(),

        %% An uncertain commit requires a reload before returning the error.
        #{db := Db} = sys:get_state(board_store),
        {ok, _} = zev_store:create(Db, board_card, #{title => ~"Saved", lane => ~"todo", changed => 14}),
        ok = zev_store:close(Db),
        ?assertEqual({error, unavailable}, board_store:edit(board_store, editor, {create, ~"Retry?"})),
        {14, _} = Recovered = cluster_board:read(),
        ?assertEqual(Recovered, board_store:read()),
        ok = gen_server:stop(Writer),
        ?assertEqual(undefined, ets:whereis(board_store)),
        {ok, Fresh} = cluster_board:start_link(writer, File),
        try ?assertEqual(Recovered, cluster_board:read()) after gen_server:stop(Fresh) end
    after
        ok = zev_metrics:detach(),
        case is_process_alive(Writer) of true -> gen_server:stop(Writer); false -> ok end,
        ok = file:delete(File)
    end.

%% Drive callbacks in one process so a failed write and a new edit
%% deterministically precede delivery of the old publication message.
reload_with_pending_flush_test() ->
    File = temp_file(),
    Edit = {edit, editor, {create, ~"Task"}},
    try
        {ok, S0} = board_store:init({test_writer, File, ~"test", #{window => mailbox}}),
        {reply, {ok, 7}, S1} = board_store:handle_call(Edit, unused, S0),
        ok = zev_store:close(maps:get(db, S1)),
        ok = zev_metrics:attach(),
        {reply, {error, unavailable}, S2} = board_store:handle_call(Edit, unused, S1),
        try
            {reply, {ok, 8}, S3} = board_store:handle_call(Edit, unused, S2),
            {noreply, S3} = board_store:handle_info(next_flush(), S3),
            ?assertMatch(#{publications := 1}, zev_metrics:snapshot()),
            {noreply, _} = board_store:handle_info(next_flush(), S3),
            ?assertMatch(#{publications := 2}, zev_metrics:snapshot())
        after board_store:terminate(normal, S2) end
    after
        ok = zev_metrics:detach(),
        ok = file:delete(File)
    end.

next_flush() ->
    receive {timeout, _, zev_batch} = Msg -> Msg after 1000 -> error(no_flush) end.

%% A whole transition from the last published revision fits in one ETS row.
%% The reader can skip several hints, including two moves of the same card.
transition_test_() ->
    [{spawn, fun() -> transition(Mode) end} || Mode <- [single, indexed]].

transition(Mode) ->
    File = temp_file(),
    Options = #{shared => true, window => mailbox, delta => Mode},
    {ok, Writer} = cluster_board:start_link(writer, File, Options),
    try
        {6, [{1, Rev, _, _} | _]} = cluster_board:read(),
        {ok, 1} = board_store:edit(board_store, editor, {move, 1, Rev, ~"doing"}),
        {7, [First | _]} = cluster_board:read(),
        ?assertEqual({patch, 7, [First]}, cluster_board:patch(6)),
        ?assertEqual({patch, 7, []}, cluster_board:patch(7))
    after gen_server:stop(Writer) end,
    {ok, Source} = board_store:start_link(test_writer, File, ~"test"),
    try
        {ok, Reader} = cluster_board:start_link(reader, File, Options),
        try
            {7, [{1, A, _, _}, {2, B, _, _} | _]} = cluster_board:read(),
            {ok, 1} = board_store:edit(test_writer, editor, {move, 1, A, ~"todo"}),
            {ok, 2} = board_store:edit(test_writer, editor, {move, 2, B, ~"done"}),
            {9, [{1, C, _, _} | _]} = board_store:read(test_writer),
            {ok, 1} = board_store:edit(test_writer, editor, {move, 1, C, ~"done"}),
            ok = cluster_board:refresh(8),
            {10, [One, Two | _]} = Latest = board_store:read(test_writer),
            ?assertEqual({patch, 10, [One, Two]}, cluster_board:patch(7)),
            case Mode of
                single ->
                    ?assertEqual({full, Latest}, cluster_board:patch(6)),
                    ?assertEqual({full, Latest}, cluster_board:patch(8));
                indexed ->
                    ?assertEqual({patch, 10, [One, Two]}, cluster_board:patch(6)),
                    ?assertEqual({patch, 10, [One]}, cluster_board:patch(9))
            end,
            ok = cluster_board:refresh(9),
            ?assertEqual({patch, 10, [One, Two]}, cluster_board:patch(7))
        after gen_server:stop(Reader) end
    after
        gen_server:stop(Source),
        ok = file:delete(File)
    end.
