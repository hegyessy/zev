-module(counter).
-moduledoc false.
-behaviour(zev_channels).
-export([authenticate/1, authorize/3, init/3, view/1, handle_request/2]).

%% A fixed test credential for the loopback example only.
authenticate(~"demo") -> {ok, editor};
authenticate(_) -> {error, forbidden}.

authorize(editor, ~"visits", _) -> true;
authorize(_, _, _) -> false.

init(editor, Topic, _) ->
    {ok, Topic, #{topics => [Topic]}}.

view(Topic) ->
    {#{~"count" => ets:lookup_element(counter, Topic, 2)}, Topic}.

handle_request(#{~"op" := ~"increment"}, Topic) ->
    Count = ets:update_counter(counter, Topic, 1),
    ok = zev_events:publish(Topic),
    {ok, #{~"count" => Count}, Topic};
handle_request(_, Topic) ->
    {error, invalid, Topic}.
