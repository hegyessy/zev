-module(attendees_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

attendees_test() ->
    ?assertEqual(non_existing, code:which(zev_relay)),
    Valid = fun(Name, Position) -> is_binary(Name) andalso is_integer(Position) end,
    Replica = zev_replica:new(8, 500, Valid),
    Origin = zev_tracker:new(1, 8),
    {ok, Key, Joined} = zev_tracker:track(self(), ~"Ana", 42, Origin),
    {Snapshot, Stream} = zev_tracker:next(Joined, zev_tracker:stream()),
    {ok, R1} = zev_replica:accept(Snapshot, 100, Replica),
    ?assertEqual({1, #{Key => {~"Ana", 42}}}, zev_replica:view(100, R1)),

    %% The viewer receives no further packets for more than 500 ms.
    {_, Empty} = zev_replica:view(601, R1),
    ?assertEqual(#{}, Empty),
    {Renewal, Sent} = zev_tracker:next(Joined, Stream),
    {resync, R2} = zev_replica:accept(Renewal, 602, R1),

    %% Ana's next snapshot includes her latest position and original key.
    {ok, Key, Moved} = zev_tracker:track(self(), ~"Ana", 55, Joined),
    {Fresh, _} = zev_tracker:next(Moved, zev_tracker:resync(Sent)),
    {ok, R3} = zev_replica:accept(Fresh, 603, R2),
    ?assertEqual({1, #{Key => {~"Ana", 55}}}, zev_replica:view(603, R3)).
