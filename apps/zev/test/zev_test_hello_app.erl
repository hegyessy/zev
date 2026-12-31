-module(zev_test_hello_app).
-behaviour(zev_app).
-export([routes/0]).
routes() -> [{get, <<"/">>, fun(_) -> zev_http:text(<<"Hello from Erlang!">>) end}].
