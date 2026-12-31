-module(zev_diagnostics_layout).
-export([render/1]).
render(#{data := Data}) -> maps:get(required, Data).
