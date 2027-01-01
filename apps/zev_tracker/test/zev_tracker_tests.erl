-module(zev_tracker_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

subscriber() -> spawn(fun() -> receive stop -> ok end end).

old_epoch_test() ->
    {_, Stream} = zev_tracker:next(zev_tracker:new(2, 1), zev_tracker:stream()),
    {ok, _, Old} = zev_tracker:track(self(), member, ~"private-value", zev_tracker:new(1, 1)),
    try zev_tracker:next(Old, Stream) of _ -> error(expected_failure)
    catch error:stale_epoch:Stack ->
        ?assertEqual(nomatch, binary:match(term_to_binary(Stack), ~"private-value"))
    after zev_tracker:untrack(self(), Old) end.

monitors_and_identity_test() ->
    Pid = subscriber(),
    try
        Local = zev_tracker:new(7, 1),
        {ok, K, S1} = zev_tracker:track(Pid, a, 1, Local),
        ?assertEqual({error,full}, zev_tracker:track(self(), b, 2, S1)),
        {ok, K, S2} = zev_tracker:track(Pid, a, 2, S1),
        {ok, Next, S3} = zev_tracker:track(Pid, b, 3, S2),
        ?assertNotEqual(K, Next),
        ?assertEqual([Pid], zev_tracker:pids(S3)),
        ?assertEqual({ok, Next, b, 3}, zev_tracker:find(Pid, S3)),
        ?assertEqual(ignore, zev_tracker:down({'DOWN',make_ref(),process,Pid,normal}, S3)),
        Pid ! stop,
        receive
            {'DOWN',_,process,Pid,_} = Msg ->
                {ok,Next,b,3,S4} = zev_tracker:down(Msg, S3),
                ?assertEqual(#{}, zev_tracker:entries(S4)),
                ?assertEqual(error, zev_tracker:find(Pid, S4)),
                ?assertEqual(ignore, zev_tracker:down(Msg, S4))
        after 1000 -> error(no_monitor)
        end
    after Pid ! stop end.

two_destinations_test() ->
    Pid = subscriber(),
    try
        {ok, A, First} = zev_tracker:track(self(), one, 0, zev_tracker:new(4, 8)),
        {ok, B, Both} = zev_tracker:track(Pid, one, 1, First),
        {Snapshot, Fast} = zev_tracker:next(Both, zev_tracker:stream()),
        {ok, R1} = zev_replica:accept(Snapshot, -500, empty()),
        ?assertEqual({4, #{A => {one,0}, B => {one,1}}}, zev_replica:view(-500, R1)),
        {ok,A,Moved} = zev_tracker:track(self(), one, 2, Both),
        {Delta, _} = zev_tracker:next(Moved, Fast),
        ?assertEqual({delta,4,2,{[],[],[{A,2}]}}, Delta),
        Left = zev_tracker:untrack(Pid, Moved),
        {CatchUp, _} = zev_tracker:next(Left, Fast),
        ?assertEqual({delta,4,2,{[],[B],[{A,2}]}}, CatchUp),
        {ok, R2} = zev_replica:accept(CatchUp, -499, R1),
        ?assertEqual({4,zev_tracker:entries(Left)}, zev_replica:view(-498,R2)),
        ?assertMatch({{snapshot,4,1,[{A,one,2}]},_}, zev_tracker:next(Left, zev_tracker:stream())),
        ?assertEqual(Left, zev_tracker:untrack(Pid, Left)),
        _ = zev_tracker:untrack(self(), Left)
    after Pid ! stop end.

empty() ->
    zev_replica:new(2, 50, fun(Id, Val) -> is_atom(Id) andalso is_integer(Val) end).

lost_change_exposed_by_renewal_test() ->
    {ok,K,Local} = zev_tracker:track(self(), one, 1, zev_tracker:new(5,2)),
    {Initial, S1} = zev_tracker:next(Local, zev_tracker:stream()),
    {ok,R1} = zev_replica:accept(Initial, 1, empty()),
    {ok,K,Moved} = zev_tracker:track(self(), one, 9, Local),
    {Lost,S2} = zev_tracker:next(Moved, S1),
    {Heartbeat,S3} = zev_tracker:next(Moved, S2),
    ?assertEqual({renew,5,3}, Heartbeat),
    ?assertEqual({resync,R1}, zev_replica:accept(Heartbeat,49,R1)),
    ?assertEqual({5,#{}}, zev_replica:view(51,R1)),
    {Fresh,S4} = zev_tracker:next(Moved, zev_tracker:resync(S3)),
    {ok,R2} = zev_replica:accept(Fresh, 52, R1),
    ?assertEqual({ignored,R2}, zev_replica:accept(Lost,53,R2)),
    {Beat,_} = zev_tracker:next(Moved, S4),
    {ok,R3} = zev_replica:accept(Beat, 100, R2),
    ?assertEqual({5,#{K => {one,9}}}, zev_replica:view(149,R3)),
    ?assertEqual({ignored,R3}, zev_replica:accept(Beat,149,R3)),
    ?assertEqual({5,#{}}, zev_replica:view(150,R3)),
    {resync,Expired} = zev_replica:accept({renew,5,6},150,R3),
    ?assertEqual({ignored,Expired}, zev_replica:accept(Fresh,151,Expired)),
    _ = zev_tracker:untrack(self(), Moved).

boot_and_key_reuse_test() ->
    {ok, A} = zev_replica:accept({snapshot,4,88,[{1,old,0}]},0,empty()),
    ?assertEqual({resync,A}, zev_replica:accept({renew,5,1},1,A)),
    {ok, B} = zev_replica:accept({snapshot,5,2,[{1,new,0}]},2,A),
    ?assertEqual({ignored,B}, zev_replica:accept({snapshot,4,99,[]},3,B)),
    ?assertEqual({invalid,B}, zev_replica:accept({snapshot,5,3,[{1,other,0}]},4,B)),
    {ok, C} = zev_replica:accept({delta,5,3,{[],[1],[]}},5,B),
    ?assertEqual({invalid,C}, zev_replica:accept({delta,5,4,{[{1,other,0}],[],[]}},6,C)),
    {ok, D} = zev_replica:accept({delta,5,4,{[{2,new,3}],[],[]}},6,C),
    ?assertEqual({5,#{2 => {new,3}}}, zev_replica:view(7,D)).

%% A restart that reuses an older boot number breaks the increasing-epoch rule.
%% The error names the mistake and repeats no identity or metadata.
stale_epoch_does_not_echo_presence_test() ->
    Marker = ~"PRESENCE-MARKER",
    Track = fun(Epoch) ->
        {ok, _, T} = zev_tracker:track(self(), {user, Marker}, #{name => Marker},
            zev_tracker:new(Epoch, 10)),
        T
    end,
    Current = Track(9),
    Stale = Track(7),
    try
        {{snapshot,9,1,[_]}, Stream} = zev_tracker:next(Current, zev_tracker:stream()),
        {Class, Reason, Stack} = try zev_tracker:next(Stale, Stream) of _ -> error(expected_failure)
            catch C:R:S -> {C, R, S} end,
        ?assertEqual({error, stale_epoch}, {Class, Reason}),
        Printed = iolist_to_binary(io_lib:format("~0tp", [{Class, Reason, Stack}])),
        ?assertEqual(nomatch, binary:match(Printed, Marker)),
        %% The stream is a value: the same and a higher epoch still send.
        ?assertMatch({{renew,9,2}, _}, zev_tracker:next(Current, Stream)),
        Rotated = Track(10),
        ?assertMatch({{snapshot,10,2,[_]}, _}, zev_tracker:next(Rotated, Stream)),
        _ = zev_tracker:untrack(self(), Rotated)
    after
        _ = zev_tracker:untrack(self(), Current),
        _ = zev_tracker:untrack(self(), Stale)
    end.

atomic_validation_test() ->
    {ok,R} = zev_replica:accept({snapshot,1,1,[{1,a,0}]},1,empty()),
    lists:foreach(fun(Packet) ->
        ?assertEqual({invalid,R}, zev_replica:accept(Packet,48,R))
    end, [bad, {renew,1.0,2}, {snapshot,1,2,[{1,a,0},{1,a,1}]},
        {snapshot,1,2,[{1,a,0},{2,a,2},{3,a,4}]},
        {delta,1,2,{[{2,b,3},{3,c,4}],[],[]}},
        {delta,1,2,{[{2,1,2}],[1],[]}},
        {delta,1,2,{[],[1],[{1,2}]}},
        {delta,1,2,{[],[1,1],[]}},
        {delta,1,2,{[],[],[{1,2},{1,3}]}},
        {delta,1,2,{[],[],[{1,bad}]}},
        {delta,1,2,{[],[],[{2,2}]}}]),
    ?assertEqual({1,#{}}, zev_replica:view(51,R)),
    Fail = zev_replica:new(2,50,fun(_,_) -> error(invalid) end),
    ?assertEqual({invalid,Fail}, zev_replica:accept({snapshot,1,1,[{1,a,0}]},1,Fail)).

full_replacement_test() ->
    {ok,_,A} = zev_tracker:track(self(), one, 0, zev_tracker:new(1,1)),
    {_, Stream} = zev_tracker:next(A, zev_tracker:stream()),
    {ok,Key,B} = zev_tracker:track(self(), two, 3, A),
    ?assertMatch({{snapshot,1,2,[{Key,two,3}]},_}, zev_tracker:next(B,Stream)),
    _ = zev_tracker:untrack(self(), B).
