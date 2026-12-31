-module(private_live_summary).
-export([mount/1, handle_info/2, render/1]).
mount(Ctx) -> private_live_fixture:mount(Ctx).
handle_info(Message, S) -> private_live_fixture:handle_info(Message, S).
render(#{todos := Todos}) ->
    zev_html:render(zev_html:element(p, #{id => ~"private-summary"},
        [integer_to_binary(length(Todos)), ~" private todos"])).
