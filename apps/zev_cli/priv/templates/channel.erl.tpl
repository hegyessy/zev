-module(@@MODULE@@).
-moduledoc false.
-behaviour(zev_channels).
-behaviour(zev_websocket).
-export([handle/1, authenticate/1, authorize/3, init/3, view/1, handle_request/2]).

%% Native only. Send credentials in the join frame over TLS.
handle(#{request := #{headers := Headers}} = Ctx) ->
    case maps:with([~"origin", ~"cookie", ~"authorization"], Headers) of
        Empty when map_size(Empty) =:= 0 ->
            Options = zev_websocket:options(#{handler => ?MODULE, close_codes => actions}),
            zev_cowboy:websocket(Ctx, zev_websocket, Options);
        _ -> zev_api:failure(403, forbidden)
    end.

%% Return {ok, Principal} after verification. Never retain the token.
authenticate(_) -> {error, forbidden}.

%% Check current access on join, view and each command.
authorize(_, _, _) -> false.

init(Principal, ~"@@NAME@@", _) -> {ok, Principal, #{topics => [~"@@NAME@@"]}};
init(_, _, _) -> {error, forbidden}.

view(Principal) -> {#{topic => ~"@@NAME@@"}, Principal}.
handle_request(_, Principal) -> {error, forbidden, Principal}.
