%% A channel that forgot the adapter's authenticate/1 callback.
-module(zev_websocket_channel_only).
-moduledoc false.
-behaviour(zev_channels).
-export([authorize/3, init/3, view/1, handle_request/2]).

authorize(_, _, _) -> true.
init(_, _, Params) -> {ok, Params, #{}}.
view(State) -> {State, State}.
handle_request(_, State) -> {ok, #{}, State}.
