%% One loopback peer. Only the master control process can cut or heal the link.
-module(cluster_link).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/4, dirty/1, command/1, init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(IP, {127,0,0,1}).
-define(OPTS, [binary, {packet,4}, {packet_size,65536}, {active,false},
    {nodelay,true}, {send_timeout,200}, {send_timeout_close,true}]).

start_link(Role, Port, Key, Mode) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, {Role,Port,Key,Mode}, []).

dirty(Kind) -> gen_server:cast(?MODULE, Kind).
command(Cmd) -> gen_server:call(?MODULE, Cmd).

init({Role, Port, Key, Mode}) ->
    Listen = case Role of
        writer ->
            {ok,L} = gen_tcp:listen(Port, [{ip,?IP},{reuseaddr,true} | ?OPTS]),
            L;
        reader -> none
    end,
    case Mode of
        board -> ok;
        _ -> erlang:send_after(100,self(),heartbeat)
    end,
    Topics = [board || Role =:= writer, Mode =/= presence] ++ [presence || Mode =/= board],
    self() ! connect,
    {ok, #{role => Role, listen => Listen, port => Port, key => Key,
        paused => false, socket => none, timer => none, relay => zev_relay:new(Topics),
        drop => false, last => none, full => true, counts => #{bytes => 0, frames => 0, acks => 0,
            hints => 0, snapshots => 0, deltas => 0, renewals => 0, dropped => 0, handshakes => 0}}}.

handle_call(status, _, S) ->
    Reply = (maps:get(counts,S))#{connected => maps:get(socket,S) =/= none,
        pending => maps:get(timer,S) =/= none},
    {reply,Reply,S};
handle_call(cut, _, S) -> {reply,ok,disconnect(S#{paused := true})};
handle_call(heal, _, S) -> {reply,ok,S#{paused := false}};
handle_call(miss_delta, _, S) -> {reply,ok,S#{drop := delta}};
handle_call(miss, _, S) -> {reply,ok,S#{drop := true}};
handle_call(repeat, _, S = #{last := Last}) when is_map(Last) ->
    apply_frame(Last,S),
    {reply,ok,S};
handle_call(_, _, S) -> {reply,invalid,S}.

handle_cast(Kind, S) -> {noreply,mark(Kind,S)}.

%% Short periodic accept attempts keep control available during a split.
handle_info(connect, S) ->
    Next = case S of
        #{paused := false, socket := none} -> connect(S);
        _ -> S
    end,
    erlang:send_after(30,self(),connect),
    {noreply,Next};
handle_info(heartbeat, S) ->
    erlang:send_after(100,self(),heartbeat),
    {noreply,mark(presence,S)};
handle_info(flush, S) -> {noreply,flush(S)};
handle_info({tcp, Sock, Data}, S = #{socket := Sock}) ->
    Next = receive_frame(json:decode(Data), S),
    case inet:setopts(Sock, [{active,once}]) of
        ok -> {noreply,Next};
        _ -> {noreply,disconnect(Next)}
    end;
handle_info({tcp_closed,Sock}, S = #{socket := Sock}) -> {noreply,disconnect(S)};
handle_info({tcp_error,Sock,_}, S = #{socket := Sock}) -> {noreply,disconnect(S)};
handle_info({timeout,Timer,ack}, S = #{timer := Timer}) -> {noreply,disconnect(S)};
handle_info(_, S) -> {noreply,S}.

connect(#{role := Role, listen := L, port := Port, key := Key} = S) ->
    Result = case Role of
        writer -> gen_tcp:accept(L,0);
        reader -> gen_tcp:connect(?IP, Port, ?OPTS, 150)
    end,
    case Result of
        {error,_} -> S;
        {ok, Sock} ->
            Auth = case Role of
                writer -> gen_tcp:recv(Sock,0,250) =:= {ok,Key} andalso gen_tcp:send(Sock,~"ready") =:= ok;
                reader -> gen_tcp:send(Sock,Key) =:= ok andalso gen_tcp:recv(Sock,0,250) =:= {ok,~"ready"}
            end,
            case Auth andalso inet:setopts(Sock,[{active,once}]) =:= ok of
                true ->
                    Next = count(handshakes,1,S#{socket := Sock, full := true}),
                    self() ! flush,
                    Next#{relay := zev_relay:resync(maps:get(relay, Next))};
                false -> gen_tcp:close(Sock), S
            end
    end.

disconnect(#{socket := Sock} = S) ->
    case Sock of none -> ok; _ -> gen_tcp:close(Sock) end,
    cancel(maps:get(timer,S)),
    S#{socket := none, timer := none}.

cancel(none) -> ok;
cancel(T) -> erlang:cancel_timer(T).

mark(_, S = #{socket := none}) -> S;
mark(Kind, S = #{relay := R}) ->
    case zev_relay:mark(Kind,R) of
        {error,unknown_topic} -> S;
        {ok,Next} ->
            case zev_relay:ready(Next) andalso not zev_relay:ready(R) of
                true -> erlang:send_after(2,self(),flush);
                false -> ok
            end,
            S#{relay := Next}
    end.

%% Only materialize current state when the peer has credit.
flush(#{socket := none} = S) -> S;
flush(#{relay := Relay} = S) ->
    case zev_relay:take(Relay) of
        idle -> S;
        {send,Id,Topics,Next} -> dispatch(Id,Topics,S#{relay := Next})
    end.

dispatch(Id,Topics,S) ->
    {Frame, Next} = lists:foldl(fun
        (board, {F,A}) -> {F#{board => cluster_board:version()}, count(hints,1,A)};
        (presence, {F,A}) ->
            P = cluster_presence:outgoing(maps:get(full,A)),
            Kind = case P of
                #{~"full" := _} -> snapshots;
                #{~"delta" := _} -> deltas;
                _ -> renewals
            end,
            {F#{presence => P}, count(Kind,1,A#{full := false})}
    end, {#{id => Id},S}, Topics),
    Timer = erlang:start_timer(1000,self(),ack),
    send(Frame,count(frames,1,Next#{timer := Timer})).

receive_frame(#{~"ack" := Id} = Ack, S = #{relay := Relay, timer := T}) ->
    case zev_relay:ack(Id,Relay) of
        stale -> S;
        {ok,Next} ->
            cancel(T),
            Ready = S#{timer := none, relay := Next},
            case Ack of
                #{~"resync" := true} -> flush(mark(presence, Ready#{full := true}));
                _ -> flush(Ready)
            end
    end;
receive_frame(#{~"id" := Id} = Frame, S) ->
    Drop = case {maps:get(drop,S), Frame} of
        {delta, #{~"presence" := #{~"delta" := _}}} -> true;
        {true, _} -> true;
        _ -> false
    end,
    {Ack, Next} = case Drop of
        true -> {#{ack => Id}, count(dropped,1,S#{drop := false})};
        false ->
            Reply = case apply_frame(Frame,S) of
                ok -> #{ack => Id};
                ignored -> #{ack => Id};
                _ -> #{ack => Id, resync => true}
            end,
            {Reply, S#{last := Frame}}
    end,
    send(Ack,count(acks,1,Next));
receive_frame(_, S) -> S.

apply_frame(F,S) ->
    case {maps:get(role,S),F} of
        {reader,#{~"board" := V}} when is_integer(V) -> cluster_board:refresh(V);
        _ -> ok
    end,
    case F of
        #{~"presence" := View} -> cluster_presence:receive_packet(View);
        _ -> ok
    end.

send(Frame, S = #{socket := Sock}) ->
    Bytes = json:encode(Frame),
    case gen_tcp:send(Sock,Bytes) of
        ok -> count(bytes,4+iolist_size(Bytes),S);
        {error,_} -> disconnect(S)
    end.

count(Key,N,S = #{counts := Counts}) ->
    S#{counts := Counts#{Key := maps:get(Key,Counts)+N}}.
