-module(zev_view_test_layout).
-export([render/1]).
render(#{content := Content, head := Head, state := State, data := #{text := Text}}) ->
    [<<"<layout>">>, zev_view:content(Content), <<"<title>">>, zev_view:escape(Text),
     <<"</title>">>, zev_view:content(Head),
     zev_view:escape(maps:get(visitor, State, <<"visitor">>)), <<"</layout>">>].
