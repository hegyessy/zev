-module(zev_live_read_only_fixture).
-behaviour(zev_live).
-export([mount/1, handle_info/2, render/1]).

mount(#{state := #{card := Title}}) -> {ok, Title}.
handle_info({title, Title}, _) -> {ok, Title}.
render(Title) -> Title.
