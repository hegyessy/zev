-module(open_tabs).
-moduledoc false.
-behaviour(zev_live).
-export([mount/1, handle_info/2, render/1]).

mount(#{live := #{connected := false}}) -> {ok, offline};
mount(#{state := #{id := Id}}) ->
    Group = {tabs, Id},
    ok = pg:join(book_edits, Group, self()),
    {Ref, Tabs} = pg:monitor(book_edits, Group),
    {ok, #{group => Group, ref => Ref, count => length(Tabs)}}.

handle_info({Ref, _, Group, _}, #{ref := Ref, group := Group} = State) ->
    {ok, State#{count := length(pg:get_members(book_edits, Group))}};
handle_info(_, State) -> {ok, State}.

render(offline) -> <<>>;
render(#{count := 1}) -> ~"Just this tab";
render(#{count := N}) -> [integer_to_binary(N), ~" tabs here"].
