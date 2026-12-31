-module(@@PAGE@@).
-behaviour(zev_page).
-export([get/1, render/1]).

get(Ctx) ->
    case zev_content:list(Ctx, @@NAME@@, #{sort => [{published_at, desc}], limit => 10}) of
        {ok, #{data := Posts, meta := Meta}} ->
            {render, #{title => ~"Journal", posts => Posts,
                has_more => maps:get(has_more, Meta, false)}};
        {error, _} -> zev_http:text(503, ~"The journal is temporarily unavailable.")
    end.

render(Ctx) ->
    %% The index keeps the application's existing site layout.
    zev_view:template(Ctx, ~"blog_@@NAME@@/index").
