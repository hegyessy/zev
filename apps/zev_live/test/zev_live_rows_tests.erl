-module(zev_live_rows_tests).
-include_lib("eunit/include/eunit.hrl").

standalone_test() ->
    Draw = fun(Item) -> self() ! {draw, Item}, Item end,
    A = {1, ~"α"}, B = {1.0, ~"🌊"},
    {~"α🌊", Cache} = zev_live_rows:render([A, B], Draw),
    {~"🌊α", Next} = zev_live_rows:render([B, A], Draw, Cache),
    {~"β", Last} = zev_live_rows:render([{1, ~"β"}], Draw, Next),
    {~"🌊", _} = zev_live_rows:render([B], Draw, Last),
    ?assertEqual([~"α", ~"🌊", ~"β", ~"🌊"], draws()),
    ?assertMatch({~"other", _}, zev_live_rows:render([A], fun(_) -> ~"other" end, Cache)),
    ?assertError(duplicate_row_key, zev_live_rows:render([A, A], Draw)),
    ?assertEqual(~"α", zev_live:rows(list, [A], fun identity/1)).

identity(X) -> X.
draws() -> receive {draw, X} -> [X | draws()] after 0 -> [] end.

limits_and_cleanup_test() ->
    Row = fun() -> zev_live:rows(a, [{1, ~"x"}], fun identity/1) end,
    Collect = fun(F) -> zev_live_rows:collect(F, #{}, 1024) end,
    ?assertError(duplicate_row_scope, Collect(fun() -> [Row(), Row()] end)),
    ?assertError(nested_live_rows, Collect(fun() ->
        zev_live:rows(a, [{1, 1}], fun(_) -> Row() end)
    end)),
    ?assertError(too_many_live_rows, Collect(fun() ->
        zev_live:rows(a, [{N, <<>>} || N <- lists:seq(1, 2049)], fun identity/1)
    end)),
    ?assertError(too_many_row_bytes, Collect(fun() ->
        zev_live:rows(a, [{1, binary:copy(~"x", 1025)}], fun identity/1)
    end)),
    ?assertError(boom, Collect(fun() -> Row(), error(boom) end)),
    ?assertEqual(undefined, get(zev_live_rows)),
    ?assertEqual({~"x", #{}, undefined}, Collect(fun() ->
        zev_live:rows(a, [{1, binary:copy(~"x", 2049)}], fun(_) -> ~"x" end)
    end)).

snapshot(Scope, Pairs, Cache) ->
    {Html, Next, Index} = zev_live_rows:collect(fun() ->
        [~"🦊<section>", zev_live:rows(Scope, Pairs, fun identity/1), ~"</section>🥝"]
    end, Cache, 262144),
    {#{html => Html, row_index => Index, instance => 1, ack => 0}, Next}.

rows() -> [{N, iolist_to_binary([~"<li>", integer_to_binary(N),
    binary:copy(~"a🌊京", 20), ~"</li>"])} || N <- lists:seq(1, 20)].

delta(Old, New, Ranges) ->
    #{slot := Edit} = zev_live_delta:regions(#{slot => New}, #{slot => Old}, 41, Ranges),
    ?assertNot(is_map_key(row_index, Edit)),
    _ = json:encode(Edit),
    Edit.

last_sent_test() ->
    [A, B | Rest] = Pairs = rows(),
    {Old, Cache} = snapshot(agent, Pairs, #{}),
    {_, Skipped} = snapshot(agent, [B | Rest], Cache),
    Changed = {2, ~"Changed 🌊"},
    {New, _} = snapshot(agent, [lists:last(Rest), Changed, A | lists:droplast(Rest)], Skipped),
    #{parts := Parts, units := Units, base := 41} = delta(Old, New, true),
    ?assertEqual(maps:get(html, New), reconstruct(maps:get(html, Old), Parts, Units)),
    ?assertNot(is_map_key(parts, delta(Old, New, false))),
    ?assertEqual(maps:remove(row_index, New), delta(#{}, New, true)),
    ?assertEqual(maps:remove(row_index, New), delta(Old#{instance => 2}, New, true)),
    ?assertEqual(#{instance => 1, ack => 1}, delta(Old, Old#{ack => 1}, true)),
    {Redacted, _} = snapshot(customer, [B | Rest], Cache),
    ?assertEqual(maps:remove(row_index, Redacted), delta(Old, Redacted, true)).

reconstruct(Old, Parts, Units) ->
    Utf16 = unicode:characters_to_binary(Old, utf8, utf16),
    Out = iolist_to_binary([case Part of
        [Start, Len] -> binary:part(Utf16, Start * 2, Len * 2);
        Bin -> unicode:characters_to_binary(Bin, utf8, utf16)
    end || Part <- Parts]),
    ?assertEqual(Units * 2, byte_size(Out)),
    unicode:characters_to_binary(Out, utf16, utf8).

multiple_groups_test() ->
    F = fun(A, B, Cache) -> zev_live_rows:collect(fun() ->
        Left = zev_live:rows(left, A, fun identity/1),
        Right = zev_live:rows(right, B, fun identity/1),
        [~"🌊", Left, ~"🦊", Right, ~"🏁"]
    end, Cache, 262144) end,
    Pairs = rows(),
    {Before, Cache, Index} = F(Pairs, Pairs, #{}),
    {After, _, Next} = F(lists:reverse(Pairs), lists:reverse(Pairs), Cache),
    #{parts := Parts, units := Units} = delta(#{instance => 1, html => Before, row_index => Index},
        #{instance => 1, html => After, row_index => Next}, true),
    ?assertEqual(After, reconstruct(Before, Parts, Units)),
    {_, _, {_, undefined}} = zev_live_rows:collect(fun() ->
        zev_live:rows(left, Pairs, fun identity/1), ~"omitted"
    end, Cache, 262144).
