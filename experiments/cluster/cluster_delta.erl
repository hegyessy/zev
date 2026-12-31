%% Preserve the experiment's compact JSON contract. The tracker deals in
%% Erlang terms. Rooms, display names and cursor positions belong here.
-module(cluster_delta).
-moduledoc false.
-export([encode/1, decode/1, client/3]).

encode({snapshot,E,N,Rows}) ->
    #{~"epoch" => E, ~"seq" => N, ~"full" => rows(Rows)};
encode({delta,E,N,{Add,Del,Move}}) ->
    #{~"epoch" => E, ~"seq" => N, ~"delta" => [rows(Add),Del,[[K,P] || {K,P} <- Move]]};
encode({renew,E,N}) -> #{~"epoch" => E, ~"seq" => N}.

rows(Rows) -> [[K,R,U,P] || {K,{R,U},P} <- Rows].

decode(#{~"epoch" := E, ~"seq" := N} = Frame) when is_integer(E), E > 0, E =< 16#ffffffff ->
    try
        case Frame of
            #{~"full" := Rows} when map_size(Frame) =:= 3 ->
                {snapshot,E,N,lists:map(fun row/1, Rows)};
            #{~"delta" := [Add,Del,Move]} when map_size(Frame) =:= 3 ->
                {delta,E,N,{lists:map(fun row/1, Add), Del, lists:map(fun([K,P]) -> {K,P} end, Move)}};
            _ when map_size(Frame) =:= 2 -> {renew,E,N};
            _ -> invalid
        end
    catch error:_ -> invalid end;
decode(_) -> invalid.

row([K,R,U,P]) when is_integer(K), K > 0, K =< 16#ffffffff -> {K,{R,U},P}.

client(none, _, {V, Tabs}) ->
    #{v => V, full => [member(K,U,P) || K := {{_,U},P} <- Tabs]};
client(Base, Old, {V, Tabs} = Current) ->
    {Add,Del,Move} = zev_tracker:changes(Old, Tabs),
    case length(Add)+length(Del)+length(Move) > 1024 of
        true -> client(none, none, Current);
        false ->
            Fields = #{add => [member(K,U,P) || {K,{_,U},P} <- Add], del => Del,
                       move => [[K,P] || {K,P} <- Move]},
            maps:merge(#{base => Base, v => V}, maps:filter(fun(_, L) -> L =/= [] end, Fields))
    end.

member(K,U,P) -> [K,U,<<"Editor ",(integer_to_binary(U))/binary>>,P].
