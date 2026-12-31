-module(zev_test_resource_renderer).
-behaviour(zev_app).
-behaviour(zev_page).
-behaviour(zev_renderer).
-export([routes/0, get/1, render/1, prepare/2, render/3]).

routes() -> [{get, <<"/">>, zev_view:page(?MODULE)}].
get(_) -> {render, #{}}.
render(Ctx) -> zev_view:template(Ctx, <<"article">>).
prepare(Directory, Options) ->
    {ok, Source} = file:read_file(filename:join(Directory, "article.txt")),
    case Source of <<"broken">> -> error(invalid_article); _ -> ok end,
    Options#{source => Source}.
render(<<"article">>, _, #{source := Source, prefix := Prefix}) -> [Prefix, Source].
