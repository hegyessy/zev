%% One writer per origin. Only local tabs have monitors. The other origin's
%% entire contribution is leased, with its high-water mark kept after expiry.
-module(cluster_presence).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/2, join/2, leave/0, cursor/1, revoke/1, view/1, stats/0,
    update/2, outgoing/1, receive_packet/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(MAX_TABS, 1024).
-define(ROOMS, [~"red", ~"blue"]).

start_link(Epoch, TTL) when is_integer(Epoch), Epoch > 0, is_integer(TTL), TTL > 0 ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, {Epoch, TTL}, []).

%% The application authenticates User. No tab IDs or display metadata on input.
join(Room, User) -> gen_server:call(?MODULE, {join, Room, User}).
leave() -> gen_server:call(?MODULE, leave).
cursor(Position) -> gen_server:call(?MODULE, {cursor, Position}).
revoke(User) -> gen_server:call(?MODULE, {revoke, User}).
view(Room) -> gen_server:call(?MODULE, {view, Room}).
stats() -> gen_server:call(?MODULE, stats).
update(Room, Base) -> gen_server:call(?MODULE, {update, Room, Base}).
outgoing(Full) -> gen_server:call(?MODULE, {outgoing, Full}).
receive_packet(Packet) -> gen_server:call(?MODULE, {packet, Packet}).

init({Epoch, TTL}) ->
    Replica = zev_replica:new(?MAX_TABS, TTL, fun valid_member/2),
    {ok, #{epoch => Epoch, ttl => TTL, lease => none, replica => Replica,
        local => zev_tracker:new(Epoch, ?MAX_TABS), stream => zev_tracker:stream(),
        remote => #{}, origin => 0, revoked => #{}, rooms => #{}, waiting => [], gaps => 0,
        dirty => #{}, relay => false, single => false, batch => zev_batch:new(5),
        expired => 0, ignored => 0, publishes => 0}}.

handle_call({join, Room, User}, {Pid, _}, #{local := Local, revoked := Revoked} = S) ->
    case lists:member(Room, ?ROOMS) andalso valid_user(User) of
        false -> {reply, {error, invalid}, S};
        true when is_map_key(User, Revoked) -> {reply, {error, revoked}, S};
        true ->
            case zev_tracker:find(Pid, Local) of
                {ok, _, {Room, User}, _} -> {reply, ok, S};
                Old ->
                    case zev_tracker:track(Pid, {Room,User}, 0, Local) of
                        {ok,_,Next} -> {reply, ok, changed(Next, [Room | rooms(Old)], S)};
                        Error -> {reply, Error, S}
                    end
            end
    end;
handle_call({cursor, Position}, {Pid, _}, #{local := Local} = S) ->
    case {valid_position(Position), zev_tracker:find(Pid, Local)} of
        {false, _} -> {reply, {error, invalid}, S};
        {true, error} -> {reply, {error, not_joined}, S};
        {true, {ok, _, _, Position}} -> {reply, ok, S};
        {true, {ok, _, {Room,_} = Id, _}} ->
            {ok,_,Next} = zev_tracker:track(Pid, Id, Position, Local),
            {reply, ok, changed(Next, [Room], S, cursor)}
    end;
handle_call(leave, {Pid, _}, #{local := Local} = S) ->
    Rooms = rooms(zev_tracker:find(Pid, Local)),
    {reply, ok, changed(zev_tracker:untrack(Pid, Local), Rooms, S)};
%% Fault injection from the lab controller. Death takes the normal DOWN path.
handle_call({kill, User}, _, #{local := Local} = S) ->
    [exit(P, kill) || P <- zev_tracker:pids(Local),
        {ok, _, {_, Id}, _} <- [zev_tracker:find(P, Local)], Id =:= User],
    {reply, ok, S};
handle_call({revoke, User}, _, #{local := Local, remote := Remote, revoked := Revoked} = S) ->
    case valid_user(User) of
        false -> {reply, {error, invalid}, S};
        true ->
            {Next, Rooms} = lists:foldl(fun(Pid, {Acc, Rs}) ->
                case zev_tracker:find(Pid, Acc) of
                    {ok, _, {R, User}, _} -> {zev_tracker:untrack(Pid, Acc), [R | Rs]};
                    _ -> {Acc, Rs}
                end
            end, {Local, []}, zev_tracker:pids(Local)),
            Hidden = [R || _ := {{R,Id},_} <- Remote, Id =:= User],
            Filtered = S#{revoked := Revoked#{User => true}},
            {reply, ok, mark(Hidden, changed(Next, Rooms, Filtered))}
    end;
handle_call({view, Room}, _, State) ->
    S = current(State),
    Tabs = visible(Room, S),
    ByUser = maps:groups_from_list(fun({{_, Id}, _}) -> Id end,
        fun({_, Cursor}) -> Cursor end, maps:values(Tabs)),
    Users = [#{id => Id, name => <<"Editor ", (integer_to_binary(Id))/binary>>,
        tabs => length(Cs), cursors => lists:sort(Cs)}
        || Id := Cs <- maps:iterator(ByUser, ordered)],
    {reply, #{users => Users, tabs => map_size(Tabs)}, S};
handle_call({update, Room, Base}, From, State) ->
    #{dirty := Dirty, waiting := Waiting} = S = current(State),
    %% Do not issue a distinct version between every two cursor changes.
    %% Each channel can hold at most one read until the pending flush.
    case is_map_key(Room, Dirty) of
        true -> {noreply, S#{waiting := [{From,Room,Base}|Waiting]}};
        false ->
            {Reply, Next} = read_room(Room, Base, S),
            {reply, Reply, Next}
    end;
handle_call({outgoing, Full}, _, #{local := Local, stream := Stream} = S) ->
    Base = case Full of true -> zev_tracker:resync(Stream); false -> Stream end,
    {Packet, Next} = zev_tracker:next(Local, Base),
    {reply, cluster_delta:encode(Packet), S#{stream := Next}};
handle_call({packet, Packet}, _, State) ->
    Now = erlang:monotonic_time(millisecond),
    #{replica := Replica, ttl := TTL, lease := Lease} = S = current(Now, State),
    case zev_replica:accept(cluster_delta:decode(Packet), Now, Replica) of
        {ok, Next} ->
            Lease =/= none andalso erlang:cancel_timer(Lease),
            Ref = erlang:start_timer(TTL, self(), expire),
            {reply, ok, refresh(Now, S#{replica := Next, lease := Ref})};
        {invalid, _} -> {reply, {error, invalid}, S};
        {ignored, _} -> {reply, ignored, S#{ignored := maps:get(ignored,S)+1}};
        {resync, _} -> {reply, resync, S#{gaps := maps:get(gaps,S)+1}}
    end;
handle_call(stats, _, State) ->
    #{local := Local, remote := Remote} = S = current(State),
    Stats = maps:with([expired, ignored, publishes, gaps], S),
    {reply, Stats#{local_tabs => map_size(zev_tracker:entries(Local)), remote_tabs => map_size(Remote)}, S}.

handle_cast(_, S) -> {noreply, S}.

handle_info({'DOWN', _, process, _, _} = Msg, #{local := Local} = S) ->
    case zev_tracker:down(Msg, Local) of
        {ok, _, {Room,_}, _, Next} -> {noreply, changed(Next, [Room], S)};
        ignore -> {noreply, S}
    end;
handle_info({timeout, Ref, expire}, #{lease := Ref} = S) ->
    {noreply, current(S)};
handle_info(Msg, State) ->
    #{batch := Batch} = S = current(State),
    {noreply, announce(zev_batch:handle_info(Msg, Batch), S)}.

valid_user(Id) -> is_integer(Id) andalso Id >= 1 andalso Id =< 1024.
valid_position(P) -> is_integer(P) andalso P >= 0 andalso P =< 1000000.

valid_member({R,U}, P) -> lists:member(R, ?ROOMS) andalso valid_user(U) andalso valid_position(P);
valid_member(_, _) -> false.

current(S) -> current(erlang:monotonic_time(millisecond), S).

current(Now, #{replica := Replica, expired := Count, remote := Remote} = S) ->
    case zev_replica:expire(Now, Replica) of
        Replica -> S;
        Next ->
            Lost = case map_size(Remote) of 0 -> 0; _ -> 1 end,
            %% The replica no longer remembers the identity behind each key.
            %% Keep version numbers increasing, but never patch across expiry.
            Rooms = maps:map(fun(_, #{v := V}) ->
                #{v => V, history => #{}, stale => true}
            end, maps:get(rooms,S)),
            refresh(Now, S#{replica := Next, rooms := Rooms, lease := none, expired := Count+Lost})
    end.

%% The cached projection exists only to decide which local rooms to wake.
refresh(Now, #{replica := Replica, origin := Prev, remote := Old} = S) ->
    case zev_replica:view(Now, Replica) of
        {Prev,Old} -> S;
        {E,Tabs} ->
            Changed = [R || R <- ?ROOMS,
                E =/= Prev orelse in_room(R,Old) =/= in_room(R,Tabs)],
            mark(Changed, S#{origin := E, remote := Tabs})
    end.

in_room(Room, Tabs) -> maps:filter(fun(_, {{R,_},_}) -> R =:= Room end, Tabs).

%% The lab controller allocates distinct boot numbers to both origins.
%% Keep revoked remote rows only as a private baseline for incoming patches.
visible(Room, #{epoch := E, local := Local, origin := Other, remote := Remote,
                revoked := Revoked}) ->
    #{<<(integer_to_binary(Origin))/binary, $., (integer_to_binary(K))/binary>> => Row
        || {Origin,Tabs} <- [{E,zev_tracker:entries(Local)}, {Other,Remote}],
           K := {{R,U},_} = Row <- Tabs, Room =:= R, not is_map_key(U,Revoked)}.

read_room(Room, Base, #{rooms := Rooms} = S) ->
    Previous = maps:get(Room, Rooms, #{v => 0, history => #{}, stale => true}),
    {Reply, Version} = update_view(Room, Base, Previous, S),
    {Reply, S#{rooms := Rooms#{Room => Version}}}.

release({From,Room,Base}, S) ->
    {Reply, Next} = read_room(Room, Base, S),
    gen_server:reply(From, Reply),
    Next.

%% Retain a bounded set of issued room views. A channel holds only its
%% version. Readers sharing a baseline reuse the same computed transition.
update_view(Room, Base, #{stale := true, v := V, history := History}, S) ->
    Tabs = visible(Room, S),
    Recent = maps:remove(V-15, History),
    update_view(Room, Base, #{v => V+1, history => Recent#{V+1 => Tabs}, cache => #{}}, S);
update_view(_, Base, #{v := V, history := History, cache := Cache} = View, _) ->
    From = case is_map_key(Base, History) of true -> Base; false -> none end,
    case Cache of
        #{From := Reply} -> {Reply, View};
        _ ->
            Reply = cluster_delta:client(From, maps:get(From, History, none), {V, maps:get(V,History)}),
            {Reply, View#{cache := Cache#{From => Reply}}}
    end.

rooms(error) -> [];
rooms({ok, _, {Room,_}, _}) -> [Room].

%% A lone cursor should not wait for a whole burst. A second cursor
%% during the first window can extend it once. zev_batch rejects the
%% superseded timer by reference. Continuous input cannot postpone a flush.
changed(Next, Rooms, S) -> changed(Next, Rooms, S, membership).
changed(_, [], S, _) -> S;
changed(Next, Rooms, S, Kind) ->
    mark(Rooms, S#{local := Next, relay := true}, Kind).

mark(Rooms, S) -> mark(Rooms, S, peer).
mark([], S, _) -> S;
mark(Rooms, #{dirty := Dirty, batch := Batch, single := Single} = S, Kind) ->
    {Alone, Timer} = case {map_size(Dirty), Kind, Single} of
        {0, cursor, _} -> {true, zev_batch:new(2)};
        {0, _, _} -> {false, zev_batch:new(5)};
        {_, cursor, true} -> {false, zev_batch:new(20)};
        _ -> {false, Batch}
    end,
    Next = maps:merge(Dirty, maps:from_keys(Rooms, true)),
    announce(zev_batch:mark(Timer), S#{dirty := Next, single := Alone}).

announce({wait, Batch}, S) -> S#{batch := Batch};
announce({flush, Batch}, #{dirty := Dirty, relay := Relay, publishes := Count,
                            rooms := Views, waiting := Waiting} = S) ->
    Relay andalso cluster_link:dirty(presence),
    lists:foreach(fun(R) -> zev_events:publish({room, R}) end, maps:keys(Dirty)),
    Stale = maps:map(fun(R,V) ->
        case is_map_key(R, Dirty) of true -> V#{stale => true}; false -> V end
    end, Views),
    Next = S#{batch := Batch, dirty := #{}, relay := false, publishes := Count+map_size(Dirty),
        rooms := Stale, waiting := []},
    lists:foldl(fun release/2, Next, Waiting).
