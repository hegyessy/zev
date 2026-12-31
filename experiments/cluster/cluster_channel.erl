%% Local lab tickets identify a user. Only the process that issues tickets
%% can change the access list. Tabs never supply IDs or display names.
-module(cluster_channel).
-moduledoc false.
-behaviour(zev_channels).
-behaviour(zev_websocket).
-export([authenticate/1, authorize/3, init/3, view/1, handle_request/2, board/0]).

authenticate(Token) ->
    case ets:lookup(tickets, Token) of
        [{_, Id}] when is_integer(Id) -> {ok, Id};
        _ -> {error, forbidden}
    end.

authorize(Id, Topic, Action) ->
    ets:member(tickets, Id) andalso allowed(Id, Topic, Action).

allowed(Id, ~"board", {request,_}) -> Id =:= 1 andalso whereis(board_store) =/= undefined;
allowed(_, ~"board", _) -> whereis(cluster_board) =/= undefined;
allowed(Id, ~"red", _) -> Id =< 512;
allowed(Id, ~"blue", _) -> Id > 512;
allowed(_, _, _) -> false.

init(_, ~"board", Params) when map_size(Params) =:= 0 ->
    monitor(process, cluster_board),
    {ok, board, #{topics => [board_store]}};
init(_, ~"board", #{~"patch" := Mode} = Params)
        when map_size(Params) =:= 1, Mode =:= ~"diff" orelse Mode =:= ~"delta" ->
    case Mode =:= ~"diff" orelse
            (ets:whereis(board_store) =/= undefined andalso ets:member(board_store, patch)) of
        false -> {error, invalid};
        true ->
            monitor(process, cluster_board),
            {ok, #{mode => Mode}, #{topics => [board_store]}}
    end;
init(_, ~"board", _) -> {error, invalid};
init(Id, Room, Params) when map_size(Params) =:= 0 ->
    monitor(process, cluster_presence),
    case cluster_presence:join(Room,Id) of
        ok ->
            {ok,{Room,none},#{topics => [{room,Room}]}};
        Error -> Error
    end;
init(_, _, _) -> {error,invalid}.

board() ->
    {V, Rows} = cluster_board:read(),
    #{version => V, cards => cards(Rows)}.

cards(Rows) ->
    [#{id => Id,rev => R,lane => L,title => T} || {Id,R,L,T} <- Rows].

view(board) -> {board(),board};
view(#{mode := ~"delta", version := Base} = State) ->
    case cluster_board:patch(Base) of
        {patch, V, Changes} ->
            {#{base => Base, version => V, changed => cards(Changes)}, State#{version := V}};
        {full, {V, Rows}} ->
            {#{version => V, cards => cards(Rows)}, State#{version := V}}
    end;
view(#{mode := ~"delta"} = State) ->
    #{version := V} = Full = board(),
    {Full, State#{version => V}};
view(#{mode := ~"diff"} = State) ->
    %% Control with the same small wire format but a revision map per socket.
    {V, Rows} = cluster_board:read(),
    Frame = case State of
        #{version := Base, revs := Revs} ->
            Changes = [C || {Id,Rev,_,_} = C <- Rows, maps:get(Id, Revs, none) =/= Rev],
            #{base => Base, version => V, changed => cards(Changes)};
        _ -> #{version => V, cards => cards(Rows)}
    end,
    {Frame, State#{version => V, revs => #{Id => Rev || {Id,Rev,_,_} <- Rows}}};
view({Room,Base}) ->
    Frame = cluster_presence:update(Room,Base),
    {Frame,{Room,maps:get(v,Frame)}}.

handle_request(#{~"op" := ~"move", ~"card" := Id, ~"rev" := Rev, ~"to" := To} = M, State)
        when (State =:= board orelse is_map(State)), map_size(M) =:= 4, is_integer(Id), is_binary(Rev), is_binary(To) ->
    case board_store:edit(board_store,editor,{move,Id,Rev,To}) of
        {ok,_} -> {ok,#{},State};
        {error,conflict} -> {error,conflict,State};
        invalid -> {error,invalid,State}
    end;
handle_request(#{~"op" := ~"cursor", ~"position" := P} = M, {_,_} = State)
        when map_size(M) =:= 2 ->
    case cluster_presence:cursor(P) of
        ok -> {ok,#{},State};
        {error,Why} -> {error,Why,State}
    end;
handle_request(_,S) -> {error,invalid,S}.
