-module(zev_error_page_layout).
-export([render/1]).
render(#{content := Content, head := Head}) ->
    [~"<main>", zev_view:content(Content), zev_view:content(Head), ~"</main>"].
