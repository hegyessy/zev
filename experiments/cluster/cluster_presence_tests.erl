-module(cluster_presence_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

tabs_and_cursors_test() ->
    with_presence(500, fun() ->
        ?assertEqual({error, invalid}, cluster_presence:join(~"green", 3)),
        ?assertEqual({error, invalid}, cluster_presence:join(~"red", ~"Editor 3")),
        ?assertEqual({error, invalid}, cluster_presence:join(~"red", 1025)),
        ok = cluster_presence:join(~"red", 3),
        ok = cluster_presence:cursor(9),
        ?assertEqual({error, invalid}, cluster_presence:cursor(-1)),
        ?assertEqual({error, invalid}, cluster_presence:cursor(1000001)),
        ?assertEqual({error, invalid}, cluster_presence:cursor(#{name => ~"Alice"})),
        Parent = self(),
        Other = spawn_link(fun() ->
            ok = cluster_presence:join(~"red", 3),
            Parent ! joined,
            receive close -> ok end
        end),
        receive joined -> ok after 500 -> error(no_join) end,
        ok = cluster_presence:receive_packet(packet(2, 1,
            [[~"red", 3, 7], [~"blue", 3, 5], [~"red", 1, 4]])),
        ?assertMatch(#{tabs := 4, users := [#{id := 1}, #{id := 3, name := ~"Editor 3",
            tabs := 3, cursors := [0, 7, 9]}]}, cluster_presence:view(~"red")),
        Other ! close,
        await_tabs(3),
        ok = cluster_presence:join(~"blue", 3),
        ?assertEqual(2, tabs(~"red")),
        ?assertEqual(2, tabs(~"blue")),
        ?assertEqual(#{~"epoch" => 1, ~"seq" => 1, ~"full" => [[3,~"blue",3,0]]}, cluster_presence:outgoing(true)),
        ?assertMatch(#{~"seq" := 2}, cluster_presence:outgoing(true)),
        ok = cluster_presence:leave(),
        ?assertEqual(1, tabs(~"blue"))
    end).

snapshot_order_and_expiry_test() ->
    with_presence(60, fun() ->
        Tabs = [[~"red", 5, 6]],
        Old = packet(7, 100, Tabs),
        Latest = packet(8, 1, [[~"red", 8, 7]]),
        ok = cluster_presence:receive_packet(Old),
        ok = cluster_presence:receive_packet(Latest),
        ?assertEqual(ignored, cluster_presence:receive_packet(packet(7, 101, Tabs))),
        ?assertEqual(ignored, cluster_presence:receive_packet(Latest)),
        ?assertMatch(#{users := [#{id := 8}]}, cluster_presence:view(~"red")),
        await_tabs(0),
        ?assertEqual(ignored, cluster_presence:receive_packet(Latest)),
        ?assertEqual(ignored, cluster_presence:receive_packet(Old)),
        ?assertEqual(0, tabs(~"red")),
        ?assertMatch(#{expired := 1, ignored := 4}, cluster_presence:stats()),
        ok = cluster_presence:receive_packet(packet(8, 2, Tabs)),
        ?assertEqual(1, tabs(~"red")),
        ok = cluster_presence:receive_packet(packet(8, 3, [])),
        ?assertEqual(0, tabs(~"red"))
    end).

delayed_leave_test() ->
    with_presence(500, fun() ->
        ok = cluster_presence:receive_packet(packet(1, 1, [[~"red", 3, 42]])),
        %% The tab left at sequence 2, then rejoined before that update arrived.
        ok = cluster_presence:receive_packet(packet(1, 3, [[~"red", 3, 7]])),
        ?assertEqual(ignored, cluster_presence:receive_packet(packet(1, 2, []))),
        ?assertMatch(#{tabs := 1, users := [#{id := 3, cursors := [7]}]},
            cluster_presence:view(~"red"))
    end).

malformed_snapshot_test() ->
    with_presence(500, fun() ->
        Tab = [~"red", 7, 9],
        ok = cluster_presence:receive_packet(packet(2, 1, [Tab])),
        lists:foreach(fun(Tabs) ->
            ?assertEqual({error, invalid}, cluster_presence:receive_packet(packet(3, 1, Tabs)))
        end, [[[~"green", 7, 1]], [Tab, [~"red", 8, -1]], [Tab ++ [~"Alice"]],
            lists:duplicate(1025, Tab)]),
        ?assertEqual(1, tabs(~"red")),
        ok = cluster_presence:receive_packet(packet(2, 2, []))
    end).

revocation_test() ->
    with_presence(500, fun() ->
        ok = cluster_presence:join(~"red", 4),
        Tabs = [[~"red", 4, 2], [~"blue", 4, 1]],
        ok = cluster_presence:receive_packet(packet(2, 1, Tabs)),
        ok = cluster_presence:revoke(4),
        ?assertEqual(0, tabs(~"red")),
        ?assertEqual(0, tabs(~"blue")),
        ?assertMatch(#{~"full" := []}, cluster_presence:outgoing(true)),
        ?assertEqual({error, revoked}, cluster_presence:join(~"blue", 4)),
        ?assertEqual({error, not_joined}, cluster_presence:cursor(1)),
        ok = cluster_presence:receive_packet(packet(3, 1, Tabs)),
        ?assertEqual(0, tabs(~"red"))
    end).

notifications_test() ->
    {ok, Started} = application:ensure_all_started(zev_channels),
    try with_presence(500, fun() ->
        {ok, Signal, _} = zev_events:subscribe([{room, ~"red"}]),
        ok = cluster_presence:join(~"red", 4),
        wake(Signal),
        ok = cluster_presence:revoke(4),
        wake(Signal),
        ?assertEqual(0, tabs(~"red")),
        ok = cluster_presence:join(~"red", 5),
        wake(Signal),
        lists:foreach(fun(I) -> ok = cluster_presence:cursor(I) end, lists:seq(1, 500)),
        wake(Signal),
        ?assertMatch(#{users := [#{cursors := [500]}]}, cluster_presence:view(~"red")),
        ?assert(maps:get(publishes, cluster_presence:stats()) < 500)
    end)
    after
        lists:member(zev_channels, Started) andalso application:stop(zev_channels)
    end.

wake(Signal) ->
    receive zev_events_changed -> zev_events:acknowledge(Signal)
    after 500 -> error(no_notification)
    end.

with_presence(TTL, Test) ->
    {ok, Pid} = cluster_presence:start_link(1, TTL),
    try Test() after gen_server:stop(Pid) end.

packet(E, N, Tabs) ->
    json:decode(iolist_to_binary(json:encode(#{epoch => E, seq => N, full => [[K|Tab] || {K,Tab} <- lists:enumerate(Tabs)]}))).

tabs(Room) -> maps:get(tabs, cluster_presence:view(Room)).
await_tabs(Count) -> await_tabs(Count, 100).
await_tabs(Count, 0) -> ?assertEqual(Count, tabs(~"red"));
await_tabs(Count, Left) ->
    case tabs(~"red") of
        Count -> ok;
        _ -> timer:sleep(5), await_tabs(Count, Left - 1)
    end.

client_incremental_test() ->
    with_presence(500, fun() ->
        R = ~"red",
        ok = cluster_presence:join(R, 9),
        #{v := V, full := [[Tab,9,~"Editor 9",0]]} = cluster_presence:update(R, none),
        ok = cluster_presence:cursor(3),
        ok = cluster_presence:cursor(7),
        ?assertEqual(#{base => V, v => V+1, move => [[Tab,7]]},
            cluster_presence:update(R, V)),
        ok = cluster_presence:leave(),
        ok = cluster_presence:join(R, 9),
        #{v := V2, add := [[Other,9,_,0]], del := [Tab]} = cluster_presence:update(R,V),
        ?assertNotEqual(Tab, Other),
        lists:foreach(fun(P) ->
            ok = cluster_presence:cursor(P),
            cluster_presence:update(R, none)
        end, lists:seq(1,20)),
        ?assertMatch(#{full := [[Other,9,_,20]]}, cluster_presence:update(R,V2))
    end).

lost_update_and_expiry_test() ->
    with_presence(80, fun() ->
        Send = fun(P) -> cluster_presence:receive_packet(cluster_delta:encode(P)) end,
        ok = Send({snapshot,2,1,[{1,{~"red",8},2}]}),
        ?assertEqual(resync, Send({renew,2,3})),
        ?assertMatch(#{users := [#{cursors := [2]}]}, cluster_presence:view(~"red")),
        ok = Send({snapshot,2,4,[{1,{~"red",8},3}]}),
        ?assertEqual(ignored, Send({delta,2,2,{[],[],[{1,3}]}})),
        ?assertEqual(#{~"epoch" => 2, ~"seq" => 5}, cluster_delta:encode({renew,2,5})),
        ok = Send({renew,2,5}),
        await_tabs(0),
        ?assertEqual(resync, Send({renew,2,6})),
        ?assertEqual(resync, Send({delta,2,7,{[],[],[{1,2}]}})),
        ?assertEqual(0, tabs(~"red")),
        ok = Send({snapshot,2,8,[{1,{~"red",8},3}]}),
        ?assertEqual(1, tabs(~"red"))
    end).

invalid_delta_test() ->
    with_presence(500, fun() ->
        ok = cluster_presence:receive_packet(packet(2, 1, [[~"red", 7, 9]])),
        lists:foreach(fun(D) ->
            ?assertEqual({error,invalid}, cluster_presence:receive_packet(
                #{~"epoch" => 2, ~"seq" => 2, ~"delta" => D}))
        end, [[[],[1],[[1,8]]], [[],[],[[9,1]]], [[],[],[[1,1000001]]],
            [[[1,~"red",8,4]],[],[]], [[],[2],[]], [[[]],[1],[]]]),
        ?assertMatch(#{users := [#{cursors := [9]}]}, cluster_presence:view(~"red")),
        ok = cluster_presence:receive_packet(#{~"epoch" => 2, ~"seq" => 2,
            ~"delta" => [[],[1],[]]}),
        ?assertEqual(0, tabs(~"red"))
    end).

%% Exercise mixed joins, cursors and departures across many baselines.
round_trip_test() ->
    R0 = zev_replica:new(1024, 500, fun(_,_) -> true end),
    _ = lists:foldl(fun(N, {Old,R}) ->
        New = #{K => {{~"red",K rem 64+1},N+K} || K <- lists:seq(N,N+119)},
        Packet = case N of
            1 -> {snapshot,3,1,[{K,Id,P} || K := {Id,P} <- New]};
            _ -> {delta,3,N,zev_tracker:changes(Old,New)}
        end,
        Wire = json:decode(iolist_to_binary(json:encode(cluster_delta:encode(Packet)))),
        {ok,Next} = zev_replica:accept(cluster_delta:decode(Wire),N,R),
        ?assertEqual({3,New}, zev_replica:view(N,Next)),
        {New,Next}
    end, {#{},R0}, lists:seq(1,100)).

frame_budget_test() ->
    %% Maximum decimal lengths for bounded tab keys and cursor positions.
    Full = #{<<"4294967295.",(integer_to_binary(16#ffffffff-I))/binary>> =>
        {{~"blue", 1024}, 1000000} || I <- lists:seq(1,1024)},
    State = cluster_delta:client(none, none, {1000000,Full}),
    Bytes = iolist_size(json:encode(#{seq => 1000000, topic => ~"blue", state => State})),
    ?assert(Bytes =< 65536),
    Departed = #{<<"1.",(integer_to_binary(K))/binary>> => {{~"blue",1024},0}
                 || K <- lists:seq(1,1024)},
    ?assertEqual(State, cluster_delta:client(999999, Departed, {1000000,Full})).

expired_baseline_test() ->
    with_presence(80, fun() ->
        R = ~"red",
        ok = cluster_presence:receive_packet(packet(2, 1, [[R, 7, 9]])),
        #{v := V, full := [[_,7,_,9]]} = cluster_presence:update(R, none),
        await_tabs(0),
        %% A recovering peer reuses a key after the replica forgot the identity.
        %% Never issue a cursor-only patch against a pre-expiry client view.
        ok = cluster_presence:receive_packet(packet(2, 2, [[R, 8, 3]])),
        ?assertMatch(#{full := [[_,8,_,3]]}, cluster_presence:update(R, V))
    end).

two_full_origins_exceed_frame_budget_test() ->
    Tabs = #{<<(integer_to_binary(E))/binary, $., (integer_to_binary(K))/binary>> =>
        {{~"blue",1024},500000} || E <- [1,2], K <- lists:seq(1,1024)},
    State = cluster_delta:client(none, none, {1,Tabs}),
    ?assert(iolist_size(json:encode(#{seq => 1, topic => ~"blue", state => State})) > 65536).
