-module(meeting_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

meeting_test() ->
    %% One link carries both a request to reread the agenda and a roster.
    Link = zev_relay:new([agenda, attendees]),
    Origin = zev_tracker:new(3, 8),
    {ok, _, Joined} = zev_tracker:track(self(), ~"Ana", speaking, Origin),
    {send, Id, Topics, R1} = zev_relay:take(zev_relay:resync(Link)),
    ?assertEqual([agenda, attendees], lists:sort(Topics)),
    {Snapshot, Stream} = zev_tracker:next(Joined, zev_tracker:stream()),

    %% Ana leaves while the receiver is still reading the initial state.
    Left = zev_tracker:untrack(self(), Joined),
    {ok, R2} = zev_relay:mark(attendees, R1),
    Valid = fun(Name, Status) -> is_binary(Name) andalso Status =:= speaking end,
    Replica = zev_replica:new(8, 500, Valid),
    {ok, Seen} = zev_replica:accept(Snapshot, 100, Replica),
    ?assertEqual({3, zev_tracker:entries(Joined)}, zev_replica:view(100, Seen)),
    {ok, R3} = zev_relay:ack(Id, R2),

    %% Only the roster changed. Build its packet when the link is ready.
    {send, Next, [attendees], R4} = zev_relay:take(R3),
    {Changes, _} = zev_tracker:next(Left, Stream),
    {ok, Gone} = zev_replica:accept(Changes, 150, Seen),
    ?assertEqual({3, #{}}, zev_replica:view(150, Gone)),
    {ok, R5} = zev_relay:ack(Next, R4),
    ?assertNot(zev_relay:pending(R5)).
