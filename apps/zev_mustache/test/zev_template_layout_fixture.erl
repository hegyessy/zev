-module(zev_template_layout_fixture).
-behaviour(zev_page).
-behaviour(zev_renderer).
-export([get/1, render/1, render/3, metadata/2]).

get(_) -> {render, #{text => ~"<test>"}}.

render(#{state := #{presentation := Options}} = Ctx) ->
    zev_view:template(Ctx, ~"main", Options).

render(~"main", #{data := #{text := Text}}, #{prefix := Prefix}) ->
    [Prefix, zev_view:escape(Text)];
render(~"layouts/site", #{data := Data, content := Content, head := Head}, #{prefix := Prefix}) ->
    [~"<custom>", Prefix, zev_view:escape(maps:get(title, Data, ~"")),
     zev_view:content(Head), zev_view:content(Content), ~"</custom>"].

metadata(_, Options) -> maps:get(metadata, Options, #{}).
