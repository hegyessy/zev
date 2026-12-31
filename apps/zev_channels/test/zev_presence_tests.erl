-module(zev_presence_tests).
-include_lib("eunit/include/eunit.hrl").

latest_data_on_departure_test() ->
    Pid = connection(),
    First = zev_presence:put(Pid, {0, 0}, zev_presence:new()),
    Last = zev_presence:put(Pid, {1, 2}, First),
    ?assertEqual(1, monitor_count(Pid)),
    ?assertEqual({ok, {1, 2}}, zev_presence:find(Pid, Last)),
    Pid ! stop,
    Msg = departure(Pid),
    {Pid, {1, 2}, Empty} = zev_presence:down(Msg, Last),
    ?assertEqual(0, map_size(Empty)),
    ?assertEqual(error, zev_presence:find(Pid, Empty)),
    ?assertEqual(ignore, zev_presence:down(Msg, Empty)),
    %% A late request can register a process that has already exited.
    Again = zev_presence:put(Pid, late, Empty),
    ?assertEqual(ignore, zev_presence:down(Msg, Again)),
    ?assertEqual({Pid, late, Empty}, zev_presence:down(departure(Pid), Again)).

two_connections_one_guest_test() ->
    A = connection(),
    B = connection(),
    First = zev_presence:put(A, guest, zev_presence:new()),
    Both = zev_presence:put(B, guest, First),
    ?assertEqual([guest, guest], zev_presence:values(Both)),
    ?assertEqual(ignore, zev_presence:down(unrelated, Both)),
    A ! stop,
    {A, guest, Remaining} = zev_presence:down(departure(A), Both),
    ?assert(is_map_key(B, Remaining)),
    ?assertEqual([guest], zev_presence:values(Remaining)),
    B ! stop,
    ?assertEqual({B, guest, #{}}, zev_presence:down(departure(B), Remaining)).

leave_one_room_test() ->
    Pid = connection(),
    West = zev_presence:put(Pid, west, zev_presence:new()),
    East = zev_presence:put(Pid, east, zev_presence:new()),
    ?assertEqual(2, monitor_count(Pid)),
    Empty = zev_presence:remove(Pid, West),
    ?assertEqual(#{}, Empty),
    ?assertEqual(Empty, zev_presence:remove(Pid, Empty)),
    ?assertEqual(1, monitor_count(Pid)),
    Other = monitor(process, Pid),
    Pid ! stop,
    receive
        {'DOWN', Other, process, Pid, _} = Msg ->
            ?assertEqual(ignore, zev_presence:down(Msg, East))
    after 1000 -> error(missing_other_monitor)
    end,
    ?assertEqual({Pid, east, Empty}, zev_presence:down(departure(Pid), East)).

connection() -> spawn_link(fun() -> receive stop -> ok end end).

monitor_count(Pid) ->
    {monitors, Monitors} = process_info(self(), monitors),
    length([ok || {process, Target} <- Monitors, Target =:= Pid]).

departure(Pid) ->
    receive
        {'DOWN', _, process, Pid, _} = Msg -> Msg
    after 1000 -> error(missing_departure)
    end.
