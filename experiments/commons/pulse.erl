-module(pulse).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([children/0, routes/0, mount/1, handle_event/3, handle_info/2, render/1]).

services() -> [edge, api, jobs].

children() ->
    [#{id => {pulse, S}, start => {pulse_feed, start_link, [S, 20, commons:demo()]}}
        || S <- services()].

path(all) -> ~"/pulse";
path(S) -> <<"/pulse/", (atom_to_binary(S))/binary>>.

label(all) -> ~"All services";
label(edge) -> ~"Edge";
label(api) -> ~"API";
label(jobs) -> ~"Jobs".

routes() ->
    zev_live:components(?MODULE,
        [{get, path(S), [zev:browser()], fun page/1} || S <- [all | services()]]).

page(Ctx) ->
    commons:page(Ctx, pulse, ~"Service latency", zev_html:raw(zev_live:component(Ctx))).

mount(#{request := #{path := Path}, live := #{connected := Connected}}) ->
    Sources = sources(Path),
    Signal = case Connected of
        true ->
            {ok, Ref, _} = zev_events:subscribe(pulse_feed:topics(Sources)),
            Ref;
        false -> undefined
    end,
    {ok, #{signal => Signal, path => Path, readings => read(Sources)}}.

sources(Path) -> [S || S <- services(), Path =:= path(all) orelse Path =:= path(S)].

%% An old wakeup can still be pending. It will refresh the new selection.
handle_event(~"watch", #{~"path" := Path}, #{signal := Signal} = State) ->
    case sources(Path) of
        [] -> {ok, State};
        Sources ->
            ok = zev_events:replace(Signal, pulse_feed:topics(Sources)),
            {ok, State#{path := Path, readings := read(Sources)}}
    end;
handle_event(_, _, State) -> {ok, State}.

read(Sources) -> [{S, pulse_feed:read(S)} || S <- Sources].

handle_info(zev_events_changed, #{signal := Signal, readings := Readings} = State) ->
    ok = zev_events:acknowledge(Signal),
    {ok, State#{readings := read([S || {S, _} <- Readings])}};
handle_info(_, State) -> {ok, State}.

render(#{path := Path, readings := Readings}) ->
    zev_html:render([
        ?Form(#{id => ~"feeds", class => ~"pulse-filters", method => ~"get",
                'data-zev-submit' => ~"watch", 'aria-label' => ~"Watch services"}, [
            ?Button(#{type => ~"submit", name => ~"path", value => path(S), formaction => path(S),
                'aria-pressed' => current(path(S), Path)}, label(S))
            || S <- [all | services()]
        ]),
        ?Div(#{class => ~"pulse-grid"}, [card(S, R) || {S, R} <- Readings]),
        ?P(#{class => ~"pulse-note"},
            ~"Simulated requests · Each chart shows the last 48 readings, newest on the right. P95 is the response time that 95% of those requests met or beat.")
    ]).

current(Path, Path) -> ~"true";
current(_, _) -> ~"false".

card(S, #{count := N, latest := Latest, samples := Values}) ->
    ?Section(#{id => atom_to_binary(S), class => ~"pulse-card",
               'data-count' => num(N), 'data-latest' => num(Latest)}, [
        ?H2(label(S)),
        case Values of
            [] -> ?P(~"Waiting for a reading…");
            _ -> trend(Values, Latest, N)
        end
    ]).

trend(Values, Latest, N) ->
    Peak = lists:max(Values),
    P95 = lists:nth(ceil(length(Values) * 0.95), lists:sort(Values)),
    Bars = [?Span(#{style => <<"height:", (num(round(100 * V / max(1, Peak))))/binary, "%">>,
                    title => <<(num(V))/binary, " ms">>}, []) || V <- lists:reverse(Values)],
    [?Div(#{class => ~"pulse-value"}, [?Strong(num(Latest)), ~" ms"]),
     ?Div(#{class => ~"pulse-bars", 'aria-hidden' => ~"true"}, Bars),
     ?Div(#{class => ~"pulse-stats"}, [
        stat(~"P95", [num(P95), ~" ms"]),
        stat(~"Peak", [num(Peak), ~" ms"]),
        stat(~"Total", num(N))
     ])].

stat(Name, Value) -> ?Div([?Span(Name), ?Strong(Value)]).
num(N) -> integer_to_binary(N).
