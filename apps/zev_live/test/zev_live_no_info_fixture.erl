-module(zev_live_no_info_fixture).
-behaviour(zev_live).
-export([mount/1, handle_event/3, render/1]).

mount(#{observer := Observer}) -> {ok, #{observer => Observer, count => 0}}.
handle_event(~"increment", _, #{count := Count} = State) -> {ok, State#{count => Count + 1}}.
render(#{observer := Observer, count := Count}) ->
    Observer ! {no_info_render, self()},
    integer_to_binary(Count).
