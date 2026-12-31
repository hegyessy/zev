-module(zev_view_fixture).
-behaviour(zev_page).
-behaviour(zev_renderer).
-export([get/1, head/1, post/1, render/1, render/3, metadata/2]).

get(#{state := #{direct := Response}}) -> Response;
get(#{state := State}) ->
    {render, #{text => maps:get(text, State, <<"<test>">>)}, maps:get(response_options, State, #{})}.
head(_) -> {render, #{text => <<"explicit head">>}}.
post(_) -> {render, #{text => <<"invalid">>}, #{status => 422, headers => #{<<"x-page">> => <<"post">>}}}.

render(#{content := _} = Ctx) -> zev_view:template(Ctx, ~"layouts/site");
render(#{state := #{plain := true}}) -> <<"plain html">>;
render(#{state := State} = Ctx) ->
    zev_view:template(Ctx, <<"main">>, maps:get(presentation, State, #{})).

render(<<"main">>, #{data := #{text := Text}}, #{prefix := Prefix}) ->
    [Prefix, zev_view:escape(Text)];
render(~"layouts/site", #{data := Data, content := Content, head := Head}, #{prefix := Prefix}) ->
    [~"<custom>", Prefix, zev_view:escape(maps:get(title, Data, ~"")),
     zev_view:content(Head), zev_view:content(Content), ~"</custom>"];
render(~"layouts/alt", #{content := Content}, _) ->
    [~"<alt>", zev_view:content(Content), ~"</alt>"].

metadata(_, Options) -> maps:get(metadata, Options, #{}).
