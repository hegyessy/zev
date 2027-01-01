-module(board_routes).
-moduledoc false.
-behaviour(zev_channels).
-behaviour(zev_websocket).
-export([compile/1, authenticate/1, authorize/3, init/3, view/1, handle_request/2]).

compile(Origin) ->
    #{~"zev-socket.js" := Script} = zev_websocket:assets(),
    Session = zev_session:middleware(#{namespace => ~"board", origin => Origin,
        same_site => strict, errors => json, store => {zev_session_mnesia, board_sessions}}),
    Browser = fun(#{request := #{headers := H}} = Ctx, Next) ->
        case {maps:get(~"origin", H, undefined), maps:is_key(~"authorization", H)} of
            {Origin, false} -> Next(Ctx);
            _ -> zev_http:json(403, #{error => forbidden})
        end
    end,
    SignedIn = zev_api:require_session(fun board_access:session/1),
    Bearer = zev_api:require_bearer(fun authenticate/1),
    BrowserGate = fun(C, Next) -> board_gate:admit(browser, C, Next) end,
    NativeGate = fun(C, Next) -> board_gate:admit(native, C, Next) end,
    Socket = zev_websocket:options(#{handler => ?MODULE, close_codes => actions, origins => [Origin]}),
    zev_web:compile([
        {get, ~"/", fun(_) -> zev_http:html(~"<!doctype html><title>Board API</title>") end},
        {get, ~"/zev-socket.js", fun(_) ->
            zev_http:response(200, #{~"content-type" => ~"text/javascript; charset=utf-8"}, Script)
        end},
        {get, ~"/ready", fun(_) -> ready() end},
        {post, ~"/login", [Browser, Session], fun login/1},
        {post, ~"/logout", [Browser, Session], fun(_) ->
            zev_session:clear(zev_http:json(#{ok => true}))
        end},
        {get, ~"/api/board", [Bearer], fun(_) ->
            response(board_site:run(fun board_store:read/1))
        end},
        {post, ~"/api/moves", [Bearer], fun move/1},
        {get, ~"/board", [Session, SignedIn], fun(_) ->
            response(board_site:run(fun board_store:read/1))
        end},
        {get, ~"/socket", [BrowserGate, Browser, Session, SignedIn],
            fun(Ctx) ->
                Identity = zev_api:principal(Ctx),
                zev_cowboy:websocket(Ctx, zev_websocket, {session, Identity, Socket})
            end},
        {get, ~"/native", [NativeGate], fun native/1}
    ], [], #{error_handler => fun zev_api:framework_error/1}).

ready() ->
    R = case board_site:ready() of
        true -> zev_http:json(#{ready => true});
        false -> zev_http:json(503, #{ready => false})
    end,
    zev_http:header(~"cache-control", ~"no-store", R).

login(#{request := #{body := Token}}) ->
    case board_access:verify(Token) of
        {ok, Grant} -> zev_session:renew(#{grant => Grant}, zev_http:json(#{ok => true}));
        _ -> zev_http:json(401, #{error => unauthorized})
    end.

move(Ctx) ->
    case zev_api:json_body(Ctx) of
        {error, Response} -> Response;
        {ok, Input} -> move(zev_api:principal(Ctx), Input)
    end.

move(Identity, Input) ->
    case command(Identity, Input) of
        {ok, Data, _} -> zev_http:json(Data);
        {error, invalid, _} -> zev_api:invalid(#{~"move" => invalid});
        {error, rate_limited, _} ->
            zev_http:header(~"retry-after", ~"10", zev_api:failure(429, rate_limited));
        {error, forbidden, _} -> zev_api:failure(403, forbidden);
        {error, Code, _} when Code =:= key_reused; Code =:= conflict -> zev_api:failure(409, Code);
        {error, Code, _} -> zev_api:failure(503, Code)
    end.

response({ok, State}) -> zev_http:json(State);
response(_) -> zev_http:json(503, #{error => unavailable}).

native(#{request := #{headers := H}} = Ctx) ->
    case maps:with([~"origin", ~"cookie", ~"authorization"], H) of
        None when map_size(None) =:= 0 ->
            zev_cowboy:websocket(Ctx, zev_websocket, #{handler => ?MODULE, close_codes => actions});
        _ -> zev_http:json(403, #{error => forbidden})
    end.

authenticate(Token) ->
    case board_access:verify(Token) of
        {ok, {Actor, _} = Grant} -> {ok, {Actor, fun() -> board_access:valid(Grant) end}};
        Error -> Error
    end.

authorize({_, Guard}, ~"board", _) -> Guard();
authorize(_, _, _) -> false.

init(Identity, ~"board", _) -> {ok, Identity, #{topics => [board]}}.
view(Identity) ->
    {ok, State} = board_site:run(fun board_store:read/1),
    {State, Identity}.

handle_request(#{~"op" := ~"move"} = Frame, Identity) ->
    command(Identity, maps:remove(~"op", Frame));
handle_request(#{~"op" := ~"receipt", ~"key" := Key} = Frame, Identity)
        when map_size(Frame) =:= 2 ->
    case board_site:run(fun(Db) -> board_store:receipt(Db, Identity, Key) end) of
        {ok, State} -> {ok, #{board => State}, Identity};
        not_found -> {error, not_found, Identity};
        Error -> failure(Error, Identity)
    end;
handle_request(_, Identity) -> {error, invalid, Identity}.

command({Actor, _} = Identity, Input) ->
    case board_gate:write(Actor) of
        ok -> commit(Identity, Input);
        full -> {error, rate_limited, Identity};
        unavailable -> {error, unavailable, Identity}
    end.

commit(Identity, Input) ->
    Result = board_site:run(fun(Db) -> board_store:move(Db, Identity, Input) end),
    case Result of
        {ok, {Status, #{revision := Version} = State}} ->
            board_sync:changed(Version),
            {ok, #{result => Status, board => State}, Identity};
        Error -> failure(Error, Identity)
    end.

failure({error, Reason}, Identity) when Reason =:= invalid; Reason =:= key_reused;
        Reason =:= conflict; Reason =:= busy; Reason =:= forbidden ->
    {error, Reason, Identity};
failure(_, Identity) -> {error, unavailable, Identity}.
