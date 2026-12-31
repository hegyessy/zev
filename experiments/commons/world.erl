-module(world).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([children/0, routes/0, mount/1, handle_event/3, handle_info/2, render/1]).

children() -> [#{id => world_map, start => {world_map, start_link, []}}].

routes() ->
    Page = fun(Ctx) ->
        commons:page(Ctx, world, ~"Island crossings", zev_html:raw(zev_live:component(Ctx)))
    end,
    zev_live:components(?MODULE, [{get, ~"/world", [zev:browser()], Page}]).

%% A static preview has no presence and never enters the world.
mount(#{live := #{connected := false}}) -> {ok, preview};
mount(#{live := #{connected := true}}) ->
    Watch = monitor(process, world_map),
    {ok, {Watch, world_map:join(0, 3, 3), #{0 => true}}}.

handle_event(~"move", #{~"dir" := Dir}, {Watch, _, Visited} = State) ->
    case #{~"east" => east, ~"west" => west, ~"north" => north, ~"south" => south} of
        #{Dir := Course} ->
            {_, Z, _, _, _} = View = world_map:move(Course),
            {ok, {Watch, View, Visited#{Z => true}}};
        _ -> {ok, State}
    end;
handle_event(_, _, State) -> {ok, State}.

handle_info(world_changed, {Watch, _, Visited}) ->
    {ok, {Watch, world_map:read(), Visited}};
handle_info({'DOWN', Watch, process, _, _}, {Watch, _, _}) ->
    %% Losing the map invalidates a crew's position. Let Live remount.
    error(world_restarted);
handle_info(_, State) -> {ok, State}.

render(preview) -> zev_html:render(?P(~"Joining the fleet…"));
render({_, {Guest, Z, X, Y, {Rev, N, Cells}}, Visited}) ->
    zev_html:render(?Div(#{id => ~"map", 'data-guest' => num(Guest), 'data-rev' => num(Rev),
            'data-zone' => num(Z), 'data-x' => num(X), 'data-y' => num(Y),
            'data-nearby' => num(N - 1)}, [
        ?Div(#{class => ~"sea", 'aria-hidden' => ~"true"}, [
            tile(I, Z, {X, Y}, Cells) || I <- lists:seq(0, 63)
        ]),
        ?Div(#{class => ~"helm"}, [
            ?Div(#{class => ~"sea-log", role => ~"status"}, [
                ?Strong([~"Sector ", sector(Z), ~"   /   ", <<($A + X)>>, num(Y + 1)]),
                ?H2(name(Z)),
                ?P([~"You are boat ", num(Guest), ~". ", nearby(N - 1)])
            ]),
            ?Form(#{id => ~"helm", method => ~"post", 'data-zev-submit' => ~"move", 'aria-label' => ~"Sail"}, [
                ?Button(#{type => ~"submit", name => ~"dir", value => D, 'aria-label' => Label}, Icon)
                || {D, Label, Icon} <- [
                    {~"north", ~"North", ~"↑"}, {~"west", ~"West", ~"←"},
                    {~"east", ~"East", ~"→"}, {~"south", ~"South", ~"↓"}]
            ]),
            ?Div(#{class => ~"logbook"}, [
                ?Div(#{class => ~"chart", 'aria-hidden' => ~"true"},
                    [?Span(#{class => chart(I, Z, Visited)}, []) || I <- lists:seq(0, 15)]),
                ?Div([?Strong([num(map_size(Visited)), ~" / 16 sectors visited"]),
                    ?P(hint(map_size(Visited)))])
            ]),
            ?P(#{class => ~"key"}, ~"Your sail is orange. Teal sails are other boats in this sector. Numbers count boats sharing a square.")
        ])
    ])).

num(N) -> integer_to_binary(N).
sector(Z) -> <<($A + Z rem 4), ($1 + Z div 4)>>.
nearby(0) -> ~"No other boats nearby.";
nearby(1) -> ~"One other boat nearby.";
nearby(N) -> [num(N), ~" other boats nearby."].
hint(16) -> ~"Voyage complete! You have charted every sector.";
hint(_) -> ~"Sail past an edge to explore the next sector. The ocean wraps around.".

chart(I, I, _) -> ~"current";
chart(I, _, Visited) when is_map_key(I, Visited) -> ~"visited";
chart(_, _, _) -> ~"unknown".

name(Z) ->
    element(Z + 1, {~"Lantern Bay", ~"Seal Sound", ~"Oyster Point", ~"Whitecap Reach",
        ~"Sand Dollar Key", ~"Kelp Strait", ~"Glass Harbor", ~"Storm Cove",
        ~"Cedar Inlet", ~"Driftwood Bay", ~"Granite Shoal", ~"Silver Narrows",
        ~"Puffin Island", ~"Gull Passage", ~"Moonrise Cape", ~"Starfish Reef"}).

tile(I, Z, Me, Cells) ->
    Cell = {I rem 8, I div 8},
    case maps:get(Cell, Cells, 0) of
        0 -> ?Span(#{class => terrain((I + 11 * Z) rem 64)}, []);
        N ->
            Class = case Cell =:= Me of true -> ~"own"; false -> ~"peer" end,
            Badge = case N of 1 -> []; _ -> ?Strong(num(N)) end,
            ?Span(#{class => Class}, Badge)
    end.

terrain(I) when I =:= 10; I =:= 29; I =:= 51 -> ~"islet";
terrain(I) when I rem 5 =:= 0 -> ~"wave";
terrain(_) -> ~"open".
