-module(@@MODULE@@).
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([mount/1, handle_event/3, render/1]).

mount(#{live := #{region := Id}}) ->
    {ok, #{id => Id, name => ~""}}.

handle_event(~"preview", #{~"name" := Name}, State) when is_binary(Name) ->
    {ok, State#{name := Name}};
handle_event(_, _, State) -> {ok, State}.

render(#{id := Id, name := Name}) ->
    Field = <<"name-", Id/binary>>,
    Greeting = case Name of ~"" -> ~"Hello, stranger."; _ -> [~"Hello, ", Name, ~"."] end,
    Tree = ?Form(#{id => <<"greeting-", Id/binary>>,
        'data-zev-change' => ~"preview", 'data-zev-submit' => ~"preview"}, [
        ?Label(#{for => Field}, ~"Your name "),
        ?Input(#{id => Field, name => ~"name", value => Name, maxlength => ~"80"}),
        ?P(#{role => ~"status"}, Greeting)
    ]),
    zev_html:render(Tree).
