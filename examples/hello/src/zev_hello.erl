-module(zev_hello).
-behaviour(zev_app).
-export([routes/0]).

routes() ->
    [{get, <<"/">>, fun(_) -> zev_http:text(<<"Hello from Erlang!">>) end}].
