-module(author_search).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([page/2, mount/1, handle_event/3, handle_info/2, render/1]).

%% A native lookup carries the draft between requests. The live component
%% receives only the query and can disappear without taking the choice.
page(#{state := #{csrf := Csrf}} = Ctx, Fields) ->
    Draft = maps:with([~"title", ~"author_id", ~"published", ~"revision"], Fields),
    Query = maps:get(~"query", Fields, <<>>),
    Html = ?Form(#{method => ~"post", id => ~"find-author",
            action => fieldnotes:action(Ctx, ~"/authors")}, [
        [?Input(#{type => ~"hidden", name => K, value => V}) || K := V <- Draft#{~"csrf" => Csrf}],
        query(~"Name or description", Query),
        ?Button(#{type => ~"submit"}, ~"Search"),
        matches(books:authors(Query), native),
        ?Button(#{type => ~"submit", name => ~"pick", value => ~"back", class => ~"link"},
            ~"Back to my draft")
    ]),
    fieldnotes:layout(Ctx, 200, #{heading => ~"Find an author",
        hint => ~"Search the catalogue, then choose a name to return to your draft.",
        editor => {zev_html, zev_html:render(Html)}}).

mount(#{live := #{connected := false}}) -> {ok, offline};
mount(#{live := #{connected := true}}) ->
    {ok, Signal, _Hub} = zev_events:subscribe([authors]),
    refresh(#{signal => Signal, query => <<>>}).

handle_event(~"search", #{~"query" := Query}, State)
        when is_binary(Query), byte_size(Query) =< 512 ->
    refresh(State#{query := Query});
handle_event(_, _, State) -> {ok, State}.

handle_info(zev_events_changed, #{signal := Signal} = State) ->
    zev_events:acknowledge(Signal),
    refresh(State);
handle_info(retry, State) -> refresh(maps:remove(retrying, State));
handle_info(_, State) -> {ok, State}.

refresh(#{query := Query} = State) ->
    case books:authors(Query) of
        {ok, _} = Found -> {ok, State#{results => Found}};
        Error when not is_map_key(retrying, State) ->
            erlang:send_after(1000, self(), retry),
            {ok, State#{results => Error, retrying => true}};
        Error -> {ok, State#{results => Error}}
    end.

render(offline) -> <<>>;
render(#{query := Query, results := Results}) ->
    zev_html:render(?Form(#{id => ~"find-author", role => ~"search",
            'data-zev-change' => ~"search", 'data-zev-submit' => ~"search"}, [
        query(~"Find an author", Query),
        matches(Results, live)
    ])).

query(Label, Query) ->
    [
        ?Label(#{for => ~"author-query"}, Label),
        ?Input(#{type => ~"search", id => ~"author-query", name => ~"query", value => Query,
            autocomplete => ~"off", maxlength => ~"120", placeholder => ~"Name or description"})
    ].

matches(Result, Mode) ->
    ?Div(#{class => ~"matches", 'aria-live' => ~"polite"}, choices(Result, Mode)).

choices({ok, #{rows := []}}, _) ->
    ?P(~"No matches. Try another name or description.");
choices({ok, #{rows := Rows, next := Next}}, Mode) ->
    [
        [?Button(button(Mode, Id), author:label(A)) || #{id := Id} = A <:- Rows],
        [?P(~"Showing the first four. Type more to narrow the list.") || Next =/= done]
    ];
choices(_, _) ->
    ?P(~"The catalogue is busy. Try again shortly.").

button(native, Id) -> #{type => ~"submit", name => ~"pick", value => integer_to_binary(Id)};
button(live, Id) -> zev_enhance:choice(~"person", Id).
