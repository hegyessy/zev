-module(zev_mustache_template_layout).
-export([render/1]).

render(#{state := State} = Ctx) ->
    zev_view:template(Ctx, ~"layouts/site", maps:get(layout_options, State, #{})).
