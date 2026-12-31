%% One owner orders moves. Zone membership follows the caller, so a crossing
%% changes exactly two views and no peer can move another player's boat.
-module(world_map).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/0, join/3, move/1, read/0, stats/0, zones/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
join(Z, X, Y) when is_integer(Z), Z >= 0, Z < 16, is_integer(X), X >= 0, X < 8,
        is_integer(Y), Y >= 0, Y < 8 ->
    gen_server:call(?MODULE, {join, Z, {X, Y}}).
move(Dir) when Dir =:= east; Dir =:= west; Dir =:= north; Dir =:= south ->
    gen_server:call(?MODULE, {move, Dir}).
read() -> gen_server:call(?MODULE, read).
stats() -> gen_server:call(?MODULE, stats).
zones() -> gen_server:call(?MODULE, zones).

init([]) ->
    {ok, #{players => zev_presence:new(), zones => #{}, waiting => #{}, dirty => #{},
        batch => zev_batch:new(25), moves => 0, peer_targets => 0, wakeups => 0}}.

handle_call({join, Z, Cell}, {Pid, _}, #{players := Ps} = S) when not is_map_key(Pid, Ps) ->
    Player = {erlang:unique_integer([positive, monotonic]), Z, Cell},
    Next = update(Z, Pid, none, Cell, S#{players := zev_presence:put(Pid, Player, Ps)}),
    {reply, view(Player, Next), Next};
handle_call({move, Dir}, {Pid, _}, #{players := Ps, zones := Zones,
        moves := Moves, peer_targets := Targets} = S) when is_map_key(Pid, Ps) ->
    {ok, {Id, From, Cell}} = zev_presence:find(Pid, Ps),
    {To, New} = step(From, Cell, Dir),
    %% Count potential recipients before batching, excluding the mover.
    {Changed, Extra} = case To =:= From of
        true -> {update(To, Pid, Cell, New, S), 0};
        false ->
            Left = update(From, Pid, Cell, none, S),
            {update(To, Pid, none, New, Left), population(To, Zones)}
    end,
    Player = {Id, To, New},
    Next = Changed#{players := zev_presence:put(Pid, Player, Ps), moves := Moves + 1,
        peer_targets := Targets + population(From, Zones) - 1 + Extra},
    {reply, view(Player, Next), Next};
handle_call(read, {Pid, _}, #{players := Ps, waiting := Waiting} = S) when is_map_key(Pid, Ps) ->
    {ok, Player} = zev_presence:find(Pid, Ps),
    {reply, view(Player, S), S#{waiting := maps:remove(Pid, Waiting)}};
handle_call(stats, _, #{players := Ps, zones := Zones, waiting := Waiting, dirty := Dirty} = S) ->
    Counts = maps:with([moves, peer_targets, wakeups], S),
    {reply, Counts#{players => map_size(Ps), zones => map_size(Zones),
        waiting => map_size(Waiting), dirty => map_size(Dirty)}, S};
handle_call(zones, _, #{zones := Zones} = S) ->
    {reply, #{Z => snapshot(Zone) || Z := Zone <- Zones}, S};
handle_call(_, _, S) -> {reply, invalid, S}.

handle_cast(_, S) -> {noreply, S}.

handle_info({'DOWN', _, process, _, _} = Msg, #{players := Ps, waiting := Waiting} = S) ->
    case zev_presence:down(Msg, Ps) of
        {Pid, {_, Z, Cell}, Rest} ->
            Next = S#{players := Rest, waiting := maps:remove(Pid, Waiting)},
            {noreply, update(Z, Pid, Cell, none, Next)};
        ignore -> {noreply, S}
    end;
handle_info(Message, #{batch := Batch} = S) ->
    {noreply, announce(zev_batch:handle_info(Message, Batch), S)}.

announce({wait, Batch}, S) -> S#{batch := Batch};
announce({flush, Batch}, #{dirty := Dirty, zones := Zones,
        waiting := Waiting, wakeups := Count} = S) ->
    %% A slow player has at most one outstanding signal, even after crossing
    %% into another zone. Reading rearms and takes a snapshot in one call.
    Next = maps:fold(fun(Z, _, Acc) ->
        Members = maps:get(members, maps:get(Z, Zones, #{}), #{}),
        maps:fold(fun
            (Pid, _, W) when is_map_key(Pid, W) -> W;
            (Pid, _, W) -> Pid ! world_changed, W#{Pid => true}
        end, Acc, Members)
    end, Waiting, Dirty),
    S#{batch := Batch, dirty := #{}, waiting := Next,
        wakeups := Count + map_size(Next) - map_size(Waiting)}.

population(Z, Zones) ->
    case Zones of #{Z := #{members := Members}} -> map_size(Members); _ -> 0 end.

view({Id, Z, {X, Y}}, #{zones := Zones}) ->
    {Id, Z, X, Y, snapshot(maps:get(Z, Zones))}.

snapshot(#{members := Members, rev := Rev, cells := Cells}) ->
    {Rev, map_size(Members), Cells}.

%% At most 64 occupied squares are copied to a reader in a crowded zone.
update(Z, Pid, From, To, #{zones := Zones, dirty := Dirty, batch := Batch} = S) ->
    #{members := Old, cells := Cells} = maps:get(Z, Zones, #{members => #{}, cells => #{}}),
    Next = case From of
        none -> Cells;
        _ when map_get(From, Cells) =:= 1 -> maps:remove(From, Cells);
        _ -> Cells#{From := maps:get(From, Cells) - 1}
    end,
    Updated = case To of
        none when map_size(Old) =:= 1 -> maps:remove(Z, Zones);
        _ ->
            {Members, Occupied} = case To of
                none -> {maps:remove(Pid, Old), Next};
                _ -> {Old#{Pid => true}, Next#{To => maps:get(To, Next, 0) + 1}}
            end,
            Zones#{Z => #{members => Members, cells => Occupied,
                rev => erlang:unique_integer([positive, monotonic])}}
    end,
    announce(zev_batch:mark(Batch), S#{dirty := Dirty#{Z => true}, zones := Updated}).

step(Z, {X, Y}, Dir) ->
    {DX, DY} = case Dir of
        north -> {0, -1}; south -> {0, 1}; east -> {1, 0}; west -> {-1, 0}
    end,
    A = (8 * (Z rem 4) + X + DX + 32) rem 32,
    B = (8 * (Z div 4) + Y + DY + 32) rem 32,
    {4 * (B div 8) + A div 8, {A rem 8, B rem 8}}.
