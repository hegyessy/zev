-module(room_probe).
-moduledoc false.
-behaviour(zev_channels).
-behaviour(zev_websocket).
-export([authenticate/1, authorize/3, init/3, view/1, handle_request/2, board/0]).

authenticate(Token) ->
    case ets:lookup(tickets, Token) of
        [{_, Role}] -> {ok, {Token, Role}};
        [] -> {error, forbidden}
    end.

authorize({Token, Role} = Id, Topic, Action) ->
    authenticate(Token) =:= {ok, Id} andalso
        case {Topic, Action} of
            {~"world", _} -> Role =:= editor;
            {~"board", {request, #{~"op" := Op}}} when Op =:= ~"move"; Op =:= ~"lose" ->
                Role =:= editor;
            {~"board", _} -> true;
            _ -> false
        end.

init({_, Role}, ~"board", Params) when map_size(Params) =:= 0; Params =:= #{~"patch" => true} ->
    monitor(process, board_store),
    ets:insert(participants, {self(), board}),
    {ok, #{role => Role, patch => map_size(Params) =:= 1},
        #{topics => [board_store], window => application:get_env(channels_probe, window, 0)}};
init(_, ~"world", #{~"z" := Z, ~"x" := X, ~"y" := Y} = Params)
        when map_size(Params) =:= 3, is_integer(Z), Z >= 0, Z < 16,
             is_integer(X), X >= 0, X < 8, is_integer(Y), Y >= 0, Y < 8 ->
    monitor(process, world_map),
    ets:insert(participants, {self(), world}),
    {_, _, _, _, _} = world_map:join(Z, X, Y),
    {ok, world, #{signal => world_changed}};
init(_, _, _) -> {error, invalid}.

board() ->
    {V, Cards} = board_store:read(),
    #{version => V, cards => [#{id => Id, rev => Rev, lane => L, title => T}
        || {Id, Rev, L, T} <- Cards]}.

view(world) ->
    {Id, Z, X, Y, {V, N, Cells}} = world_map:read(),
    {#{player => Id, z => Z, x => X, y => Y, rev => V, count => N,
       cells => [[A, B, C] || {A, B} := C <- Cells]}, world};
view(S) ->
    View = board(),
    {payload(View, S), remember(View, S)}.

handle_request(#{~"op" := Op, ~"card" := Id, ~"rev" := Rev, ~"to" := To} = M, #{role := Role} = S)
        when (Op =:= ~"move" orelse Op =:= ~"lose"), map_size(M) =:= 4,
             is_integer(Id), is_binary(Rev), is_binary(To) ->
    case board_store:edit(board_store, Role, {move, Id, Rev, To}) of
        {ok, _} when Op =:= ~"lose" -> exit(simulated_lost_reply);
        {ok, _} -> {ok, #{}, S};
        {error, conflict} -> {error, conflict, S};
        {error, _} -> exit(unknown_outcome);
        Reason -> {error, Reason, S}
    end;
handle_request(#{~"op" := ~"step", ~"dir" := Dir} = M, world) when map_size(M) =:= 2 ->
    case #{~"east" => east, ~"west" => west, ~"north" => north, ~"south" => south} of
        #{Dir := D} ->
            {_, Z, X, Y, _} = world_map:move(D),
            {ok, #{z => Z, x => X, y => Y}, world};
        _ -> {error, invalid, world}
    end;
handle_request(_, S) -> {error, invalid, S}.

%% Board-only experiment. Moves keep the same set of card IDs. A new join
%% always gets the whole board, no shared history and no per-edit replay.
remember(#{cards := Cards, version := V}, S = #{patch := true}) ->
    S#{base => V, revs => #{Id => Rev || #{id := Id, rev := Rev} <- Cards}};
remember(_, S) -> S.

payload(#{cards := Cards, version := V}, #{base := Base, revs := Revs}) when length(Cards) =:= map_size(Revs) ->
    #{base => Base, version => V,
        changed => [C || #{rev := Rev, id := Id} = C <- Cards, maps:get(Id, Revs, none) =/= Rev]};
payload(View, _) -> View.
