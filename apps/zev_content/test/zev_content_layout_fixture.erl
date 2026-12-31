-module(zev_content_layout_fixture).
-export([render/3]).
render(Name, #{data := Data, content := Content, head := Head}, _) ->
    [~"<layout>", zev_view:escape(Name), ~"<url>", zev_view:escape(maps:get(url, Data, <<>>)),
        ~"</url>", zev_view:content(Head), zev_view:content(Content), ~"</layout>"].
