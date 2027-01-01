-module(zev_error_page_app).
-behaviour(zev_app).
-behaviour(zev_page).
-export([routes/0, get/1, show/1, change/1, render/1]).

routes() ->
    [{get, ~"/", zev_view:page(?MODULE)},
     {get, ~"/crash", fun(_) -> error({failed, ~"private exception payload"}) end},
     {get, ~"/json", fun(_) -> zev_http:json(404, #{error => ~"deliberate"}) end},
     {get, ~"/text", fun(_) -> zev_http:text(500, ~"deliberate") end},
     {get, ~"/session-start", [zev:browser()], fun(_) ->
         zev_session:ensure(zev_http:text(~"ready")) end},
     {get, ~"/session", [zev:browser()], fun(Ctx) ->
         zev_http:text(term_to_binary(zev_session:get(value, Ctx, unchanged))) end},
     {get, ~"/session-crash", [zev:browser()], zev_view:page(?MODULE, change)}].

get(_) -> {render, #{template => ~"normal"}}.
show(#{error := Error}) ->
    {render, Error#{template => ~"error"}, #{status => maps:get(status, Error)}}.
change(_) ->
    zev_session:put(value, changed, {render, #{template => ~"missing"}}).
render(#{data := #{template := Name}} = Ctx) -> zev_view:template(Ctx, Name).
