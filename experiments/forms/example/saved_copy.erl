-module(saved_copy).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([mount/1, handle_info/2, render/1]).

%% Subscribe before reading so a save during the read wakes us again.
mount(#{live := #{connected := false}}) -> {ok, offline};
mount(#{state := #{id := Id}}) ->
    {ok, Signal, _Hub} = zev_events:subscribe([{book, Id}]),
    refresh(#{id => Id, signal => Signal, watch => none}).

handle_info({input, watch, none}, State) ->
    {ok, State#{watch := none}};
handle_info({input, watch, {published, _} = Watch}, State) ->
    refresh(State#{watch := Watch});
handle_info(zev_events_changed, #{signal := Signal} = State) ->
    zev_events:acknowledge(Signal),
    refresh(State);
handle_info(retry, State) -> refresh(maps:remove(retrying, State));
handle_info(_, State) -> {ok, State}.

refresh(#{id := Id} = State) ->
    case books:saved_copy(Id) of
        {ok, Copy} -> {ok, State#{copy => Copy}};
        not_found -> {ok, State#{copy => gone}};
        _ when not is_map_key(retrying, State) ->
            erlang:send_after(1000, self(), retry),
            {ok, State#{copy => waiting, retrying => true}};
        _ -> {ok, State#{copy => waiting}}
    end.

render(offline) -> ~"Waiting for the saved copy…";
render(#{copy := waiting}) -> render(offline);
render(#{copy := gone}) -> ~"This book is gone.";
render(#{copy := #{title := Title, published := Date}, watch := Watch}) ->
    zev_html:render([Title, comparison(Watch, Date)]).

comparison(none, _) -> [];
comparison({published, Date}, Date) ->
    ?P(#{class => ~"watching"}, [~"Checking publication date · ", date_label(Date)]);
comparison({published, Before}, Now) ->
    ?Div(#{class => ~"date-change"}, [
        ?Strong(~"The publication date changed while you were checking it."),
        ?Dl([
            ?Div([?Dt(~"When you started"), ?Dd(date_label(Before))]),
            ?Div([?Dt(~"Saved now"), ?Dd(date_label(Now))])
        ]),
        ?Button(zev_enhance:choice(~"date", Now), action(Now))
    ]).

action(<<>>) -> ~"Clear my draft date";
action(_) -> ~"Use this date in my draft".

date_label(<<>>) -> ~"No date";
date_label(Date) -> Date.
