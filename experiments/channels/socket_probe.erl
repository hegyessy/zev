-module(socket_probe).
-moduledoc false.
-behaviour(cowboy_websocket).
-export([init/2, websocket_init/1, websocket_handle/2, websocket_info/2, terminate/3]).

init(Req = #{method := ~"GET", path := ~"/board"}, _) ->
    case cowboy_req:header(~"authorization", Req) of
        <<"Bearer ", Key/binary>> ->
            case room_probe:authenticate(Key) of
                {error, _} -> reject(403, Req);
                _ ->
                    Headers = #{~"content-type" => ~"application/json", ~"cache-control" => ~"no-store"},
                    {ok, cowboy_req:reply(200, Headers, json:encode(room_probe:board()), Req), none}
            end;
        _ -> reject(403, Req)
    end;
init(Req, _) -> zev_websocket:init(Req, #{handler => room_probe}).

reject(Code, Req) -> {ok, cowboy_req:reply(Code, Req), none}.

%% Include sockets in the same queue sampler as the old experiment.
websocket_init(S) ->
    ets:insert(participants, {self(), socket}),
    zev_websocket:websocket_init(S).
websocket_handle(Frame, S) -> zev_websocket:websocket_handle(Frame, S).
websocket_info(Msg, S) -> zev_websocket:websocket_info(Msg, S).
terminate(_, _, none) -> ok;
terminate(Reason, Req, S) -> zev_websocket:terminate(Reason, Req, S).
