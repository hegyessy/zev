-module(@@MODULE@@).
-export([handle/1]).

handle(_Ctx) -> zev_http:text(<<"Ready">>).
