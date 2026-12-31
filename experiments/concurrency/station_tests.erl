-module(station_tests).
-include_lib("eunit/include/eunit.hrl").

one_winner_test() ->
    {conflict, #{epoch := Epoch, version := N}} = station_room:edit(station_notes, ~"", 0, []),
    Results = race(fun(I) -> station_room:edit(station_notes, Epoch, N, [integer_to_binary(I)]) end),
    [Saved] = [Note || {_, {ok, Note}} <- Results],
    ?assertEqual(N + 1, maps:get(version, Saved)),
    ?assertEqual([maps:get(text, Saved)], [integer_to_binary(I) || {I, {ok, _}} <- Results]),
    ?assertEqual(lists:duplicate(63, Saved), [View || {_, {conflict, View}} <- Results]).

concurrent_insert_test() ->
    {conflict, #{epoch := E, version := V}} = station_room:edit(station_notes, ~"", 0, []),
    Put = fun(N, Edit) -> station_room:edit(station_notes, E, N, Edit) end,
    {ok, #{ids := [_, Anchor], version := N}} = Put(V, [~"ab"]),
    Results = race(fun(I) -> Put(N, {insert, Anchor, <<(I + 32)>>}) end),
    Ordered = lists:sort([{Version, I + 32} || {I, {ok, #{version := Version}}} <- Results]),
    ?assertEqual(64, length(Ordered)),
    Expected = list_to_binary([$a, [C || {_, C} <- Ordered], $b]),
    {ok, #{text := Appended, version := Last} = Note} = Put(N, {insert, 0, ~"🌲"}),
    ?assertEqual(<<Expected/binary, "🌲"/utf8>>, Appended),
    ?assertEqual({conflict, Note}, Put(Last + 1, {insert, 0, ~"?"})),
    ?assertEqual({conflict, Note}, station_room:edit(station_notes, ~"old", N, {insert, 0, ~"?"})),
    Large = {insert, 0, binary:copy(~"x", 4096)},
    ?assertEqual({conflict, Note}, Put(N, Large)),
    ?assertEqual(invalid, Put(Last, Large)),
    {ok, Empty} = Put(Last, []),
    ?assertEqual({conflict, Empty}, Put(N, {insert, Anchor, ~"?"})).

disjoint_replacements_test() ->
    {conflict, #{epoch := E, version := V}} = station_room:edit(station_notes, ~"", 0, []),
    {ok, #{ids := Ids, version := N}} =
        station_room:edit(station_notes, E, V, [binary:copy(~"x|", 64)]),
    Results = race(fun(I) ->
        [X, Bar | _] = lists:nthtail(2 * I - 2, Ids),
        Text = case I rem 2 of 0 -> ~""; 1 -> ~"🌲" end,
        station_room:edit(station_notes, E, N, {replace, Bar, [X], Text})
    end),
    ?assertEqual(64, length([ok || {_, {ok, _}} <- Results])),
    Last = station_room:snapshot(station_notes),
    ?assertEqual(binary:copy(~"🌲||", 32), maps:get(text, Last)),
    [Removed, Right | _] = Ids,
    ?assertEqual({conflict, Last},
        station_room:edit(station_notes, E, N, {replace, Right, [Removed], ~"?"})).

guarded_span_test() ->
    Note = #{text => ~"a1🌲2b", ids => [10, 11, 12, 13, 14], version => 4},
    Apply = fun(Before, Remove) ->
        station_editor:apply_edit(Note, {replace, Before, Remove, ~"!"})
    end,
    %% A new character inside the deleted span must survive.
    ?assertMatch({ok, #{text := ~"a🌲!b"}}, Apply(14, [11, 13])),
    ?assertMatch({ok, #{text := ~"a1🌲!"}}, Apply(0, [13, 14])),
    [?assertEqual(conflict, Apply(14, Bad)) ||
        Bad <- [[99], [14], [11, 11], [13, 11], [false]]],
    ?assertEqual(conflict, Apply(99, [11])).

checkpoint_test() ->
    Zero = #{ids => [], text => ~"", version => 0, epoch => ~"epoch"},
    Append = fun(Note, View, Text) ->
        Edit = {insert, 0, Text},
        {ok, Next} = station_editor:apply_edit(Note, Edit),
        {Next, station_editor:advance(Edit, Note, Next, View)}
    end,
    {First, View} = Append(Zero, station_editor:preview(Zero), ~"🌲secret"),
    {_, Log, _} = View,
    ?assertEqual([[0, ~"🌲secret", maps:get(ids, First)]], json:decode(<<$[, Log/binary, $]>>)),
    Delete = {replace, 0, maps:get(ids, First), ~""},
    {ok, Deleted} = station_editor:apply_edit(First, Delete),
    Clean = station_editor:advance(Delete, First, Deleted, View),
    ?assertEqual(station_editor:preview(Deleted), Clean),
    {Full, Rotated} = Append(First, View, binary:copy(~"a", 4000)),
    ?assertEqual(station_editor:preview(Full), Rotated).

identity_test() ->
    Note = #{text => ~"a🌲b", ids => [1, 2, 3], version => 1},
    {ok, #{text := ~"a🌲!", ids := [1, 2, New]}} = station_editor:apply_edit(Note, [1, 2, ~"!"]),
    ?assertNot(lists:member(New, [1, 2, 3])),
    [?assertEqual(invalid, station_editor:apply_edit(Note, Bad)) ||
        Bad <- [[2, 1], [1, 1], [4], [false], [<<0>>], [binary:copy(~"a", 4097)],
            [binary:copy(~"\n", 256)]]].

independent_rooms_test() ->
    ok = sys:suspend(station_notes),
    try
        {conflict, #{epoch := Epoch, version := N}} = station_room:edit(station_log, ~"", 0, []),
        {ok, #{text := ~"# Log"}} = station_room:edit(station_log, Epoch, N, [~"# Log"])
    after sys:resume(station_notes) end.

last_edit_wakes_reader_test_() ->
    {spawn, fun last_edit_wakes_reader/0}.

last_edit_wakes_reader() ->
    {ok, Signal, _} = zev_events:subscribe([station_log]),
    {conflict, #{epoch := E, version := N}} = station_room:edit(station_log, ~"", 0, []),
    {ok, First} = station_room:edit(station_log, E, N, [~"first"]),
    receive zev_events_changed -> ok after 1000 -> error(no_first_update) end,
    ok = zev_events:acknowledge(Signal),
    {ok, Last} = station_room:edit(station_log, E, N, {insert, 0, ~" and last"}),
    receive zev_events_changed -> ok after 1000 -> error(no_final_update) end,
    ?assertEqual(Last, station_room:snapshot(station_log)),
    View = station_editor:advance({insert, 0, ~" and last"}, First, Last, station_editor:preview(First)),
    ?assertEqual({View, []}, station_room:read(station_log)).

slow_reader_test() ->
    {ok, Signal, _} = zev_events:subscribe([station_poll]),
    race(fun(I) ->
        ok = station_room:vote(I, ~"ridge"),
        ok = station_room:vote(I, ~"ridge"),
        ok = station_room:vote(I, ~"lake")
    end),
    receive zev_events_changed -> ok after 1000 -> error(no_wakeup) end,
    receive zev_events_changed -> error(duplicate_wakeup) after 0 -> ok end,
    ok = zev_events:acknowledge(Signal),
    ?assertEqual(#{~"ridge" => 0, ~"lake" => 64}, station_room:read(station_poll)),
    ok = station_room:vote(1, ~"ridge"),
    receive zev_events_changed -> ok after 1000 -> error(lost_wakeup) end.

race(Fun) ->
    Parent = self(),
    Pids = [spawn_link(fun() ->
        receive go -> Parent ! {done, I, Fun(I)} end
    end) || I <- lists:seq(1, 64)],
    [Pid ! go || Pid <- Pids],
    [receive {done, I, Result} -> {I, Result} after 2000 -> error(timeout) end || _ <- Pids].
