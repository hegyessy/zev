-module(cluster_desk_channel).
-moduledoc false.
-behaviour(zev_channels).
-behaviour(zev_websocket).
-export([authenticate/1, authorize/3, init/3, view/1, handle_request/2]).

authenticate(Token) ->
    case ets:lookup(tickets, Token) of
        [{_, Id}] when is_integer(Id) -> cluster_desk:grant(Id);
        _ -> {error, forbidden}
    end.

authorize(Grant, ~"desk", {request, _}) ->
    {_, {_, Role}, _} = Grant,
    Role =:= agent andalso cluster_desk:current(Grant);
authorize(Grant, ~"desk", _) -> cluster_desk:current(Grant);
authorize(_, _, _) -> false.

init({Id, Scope, _} = Grant, ~"desk", Params) when map_size(Params) =:= 0 ->
    monitor(process, cluster_desk),
    {ok, Grant, #{topics => [{desk, Scope}, {grant, Id}]}};
init(_, _, _) -> {error, invalid}.

view(Grant) -> {cluster_desk:read(Grant), Grant}.

handle_request(#{~"op" := Op, ~"ticket" := I, ~"text" := Text} = M, Grant)
        when map_size(M) =:= 3, (Op =:= ~"reply" orelse Op =:= ~"note") ->
    Field = case Op of ~"reply" -> reply; ~"note" -> note end,
    case cluster_desk:edit(Grant, I, Field, Text) of
        ok -> {ok, #{}, Grant};
        Error -> {error, Error, Grant}
    end;
handle_request(_, Grant) -> {error, invalid, Grant}.
