%% Read actual HTML rather than depending on attribute order or quoting.
-module(zev_tool_html).
-export([input/2, fields/1, links/1]).

input(Html, Name) ->
    Values = [Value || {Field, Value} <- fields(Html), Field =:= Name],
    case Values of
        [Value] when byte_size(Value) > 0 -> Value;
        _ -> error({expected_one_input, Name, Values})
    end.

fields(Html) ->
    Event = fun
        ({startElement, _, <<"input">>, _, Attrs}, _, {Select, Values}) ->
            case maps:from_list([{Key, Value} || {_, _, Key, Value} <- Attrs]) of
                #{<<"name">> := Name, <<"value">> := Value} -> {Select, [{Name, Value} | Values]};
                _ -> {Select, Values}
            end;
        ({startElement, _, <<"select">>, _, Attrs}, _, {none, Values}) ->
            Select = maps:get(<<"name">>, maps:from_list(
                [{Key, Value} || {_, _, Key, Value} <- Attrs]), none),
            {Select, Values};
        ({startElement, _, <<"option">>, _, Attrs}, _, {Name, Values}) when Name =/= none ->
            Attributes = maps:from_list([{Key, Value} || {_, _, Key, Value} <- Attrs]),
            case {maps:is_key(<<"selected">>, Attributes), maps:find(<<"value">>, Attributes)} of
                {true, {ok, Value}} -> {Name, [{Name, Value} | Values]};
                _ -> {Name, Values}
            end;
        ({endElement, _, <<"select">>, _}, _, {_Select, Values}) -> {none, Values};
        (_, _, State) -> State
    end,
    {ok, {none, Values}, _Warnings} = htmerl:sax(Html,
        [{event_fun, Event}, {user_state, {none, []}}]),
    lists:reverse(Values).

links(Html) ->
    [{Rel, Href} || #{<<"rel">> := Rel, <<"href">> := Href} <- attributes(Html, <<"a">>),
        Rel =:= <<"next">> orelse Rel =:= <<"prev">>].

attributes(Html, Tag) ->
    Event = fun
        ({startElement, _, Name, _, Attrs}, _, Values) when Name =:= Tag ->
            Fields = maps:from_list([{Key, Value} || {_, _, Key, Value} <- Attrs]),
            [Fields | Values];
        (_, _, Values) -> Values
    end,
    {ok, Values, _Warnings} = htmerl:sax(Html, [{event_fun, Event}, {user_state, []}]),
    lists:reverse(Values).
