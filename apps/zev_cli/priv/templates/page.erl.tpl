-module(@@MODULE@@).
-behaviour(zev_page).
-export([get/1, render/1]).

get(_Ctx) ->
    {render, #{title => <<"@@TITLE@@">>}}.

render(Ctx) ->
    zev_view:template(Ctx, <<"@@TEMPLATE@@">>@@SCRIPT_OPTIONS@@).
