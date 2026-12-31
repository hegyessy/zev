-module(station_poll).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([page/1, mount/1, handle_event/3, handle_info/2, render/1]).

page(Ctx) ->
    station:page(Ctx, 200, ~"Where should we survey next?", zev_html:raw(zev_live:component(Ctx))).

mount(Ctx) ->
    Signal = station_room:subscribe(station_poll, Ctx),
    Voter = crypto:hash(sha256, zev_session:token(Ctx)),
    {ok, #{signal => Signal, voter => Voter, counts => station_room:read(station_poll), notice => ~""}}.

handle_event(~"vote", #{~"choice" := Choice}, #{voter := Voter, counts := Counts} = State)
        when is_map_key(Choice, Counts) ->
    Message = case station_room:vote(Voter, Choice) of
        ok -> ~"Vote recorded.";
        full -> ~"This poll is full."
    end,
    {ok, State#{notice := Message}};
handle_event(_, _, State) -> {ok, State}.

handle_info(zev_events_changed, #{signal := Signal} = State) ->
    ok = zev_events:acknowledge(Signal),
    {ok, State#{counts := station_room:read(station_poll)}};
handle_info(_, State) -> {ok, State}.

render(#{counts := #{~"ridge" := Ridge, ~"lake" := Lake}, notice := Message}) ->
    Total = Ridge + Lake,
    zev_html:render(?Form(#{id => ~"poll", method => ~"post", 'data-zev-submit' => ~"vote"}, [
        ?Strong(#{id => ~"total", role => ~"status"}, [integer_to_binary(Total), ~" votes"]),
        ?P(~"Choose a route. You can change your vote from any tab in this session."),
        option(~"ridge", ~"Cedar Ridge", Ridge, Total),
        option(~"lake", ~"Mirror Lake", Lake, Total),
        ?P(#{role => ~"status"}, Message)
    ])).

option(Key, Name, N, Total) ->
    ?Div(#{class => ~"option"}, [
        ?Button(#{name => ~"choice", value => Key, type => ~"submit"}, Name),
        zev_html:element(~"meter", #{value => integer_to_binary(N), max => integer_to_binary(max(1, Total)), 'aria-label' => Name}, integer_to_binary(N)),
        ?Strong(#{id => Key}, integer_to_binary(N))
    ]).
