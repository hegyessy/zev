-module(board_gate).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/2, admit/3, write/1, status/0, init/1, handle_call/3,
    handle_info/2, handle_cast/2, format_status/1]).
-ifdef(TEST).
-export([take/4]).
-endif.

-define(MAX_ACTORS, 1024).
-define(WINDOW_MS, 10000).

start_link(Limit, Writes) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, {Limit, Writes}, []).

%% Run outside session middleware. A rejected handshake never reserves capacity.
admit(Kind, #{request := Req} = Ctx, Next) ->
    case Next(Ctx) of
        #{status := 101} = Upgrade ->
            Pid = maps:get(websocket_connection, Req),
            case gen_server:call(?MODULE, {reserve, Kind, Pid}) of
                ok -> Upgrade;
                full -> zev_http:header(~"cache-control", ~"no-store",
                    zev_api:failure(429, capacity))
            end;
        Response -> Response
    end.

write(Actor) -> request({write, Actor}).
status() -> request(status).

request(Message) ->
    try gen_server:call(?MODULE, Message, 1000)
    catch exit:_ -> unavailable end.

init({Limit, Writes}) ->
    process_flag(sensitive, true),
    erlang:send_after(1000, self(), sweep),
    {ok, #{limit => Limit, writes => Writes, active => #{}, actors => #{},
        socket_denials => 0, write_denials => 0}}.

handle_call({reserve, Kind, Pid}, _, #{limit := Limit, active := Active} = State) ->
    %% A native connection has no principal until its first successful join.
    %% Keep half the budget available to authenticated browser handshakes.
    case map_size(Active) >= Limit orelse (Kind =:= native andalso native(Active) >= Limit div 2) of
        true -> {reply, full, increment(socket_denials, State)};
        false ->
            Ref = monitor(process, Pid),
            {reply, ok, State#{active := Active#{Ref => Kind}}}
    end;
handle_call({write, Actor}, _, #{actors := Actors, writes := Writes} = State) ->
    case take(Actor, erlang:monotonic_time(millisecond), Writes, Actors) of
        full -> {reply, full, increment(write_denials, State)};
        New -> {reply, ok, State#{actors := New}}
    end;
handle_call(status, _, #{active := Active} = State) ->
    Counts = maps:with([limit, writes, socket_denials, write_denials], State),
    {reply, Counts#{sockets => map_size(Active), native => native(Active)}, State};
handle_call(_, _, State) -> {reply, unsupported, State}.

%% Identity comes from a verified grant, never a connection or request field.
%% Do not evict a live window just because another actor has arrived.
take(Actor, Now, Limit, Actors) ->
    case maps:find(Actor, Actors) of
        {ok, {End, Used}} when Now < End, Used < Limit -> Actors#{Actor := {End, Used + 1}};
        {ok, {End, _}} when Now < End -> full;
        error when map_size(Actors) >= ?MAX_ACTORS -> full;
        _ -> Actors#{Actor => {Now + ?WINDOW_MS, 1}}
    end.

native(Active) -> map_size(maps:filter(fun(_, V) -> V =:= native end, Active)).
increment(Key, State) -> maps:update_with(Key, fun(N) -> N + 1 end, State).

handle_info(sweep, #{actors := Actors} = State) ->
    Now = erlang:monotonic_time(millisecond),
    New = maps:filter(fun(_, {End, _}) -> Now < End end, Actors),
    erlang:send_after(1000, self(), sweep),
    {noreply, State#{actors := New}};
handle_info({'DOWN', Ref, process, _, _}, #{active := Active} = State) ->
    {noreply, State#{active := maps:remove(Ref, Active)}};
handle_info(_, State) -> {noreply, State}.
handle_cast(_, State) -> {noreply, State}.
format_status(Status) ->
    maps:map(fun(log, _) -> []; (_, _) -> redacted end, Status).
