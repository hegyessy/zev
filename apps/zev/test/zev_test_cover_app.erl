-module(zev_test_cover_app).
-behaviour(zev_app).
-export([routes/0]).
routes() -> [{get, <<"/">>, fun(_) -> zev_http:text(<<"covered">>) end}].
