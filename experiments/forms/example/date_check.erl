-module(date_check).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([mount/1, handle_event/3, handle_info/2, outputs/1, render/1]).

mount(#{live := #{connected := false}}) ->
    {ok, offline};
mount(#{live := #{connected := true}, state := #{id := Id}}) ->
    {Ref, Members} = pg:monitor(book_edits, {date, Id}),
    {ok, #{id => Id, ref => Ref, checking => none, others => Members =/= []}}.

%% Capture the saved date once. Another editor might save before anyone
%% receives the offer, and an interested component can restart at any time.
handle_event(~"start", _, #{id := Id, checking := none} = S) ->
    case books:saved_copy(Id) of
        {ok, #{published := Date}} ->
            ok = pg:join(book_edits, {date, Id}, self()),
            {ok, maps:remove(error, S#{checking := {published, Date}})};
        not_found -> {ok, S#{error => ~"This book is gone."}};
        _ -> {ok, S#{error => ~"Couldn’t read the saved date. Try again."}}
    end;
handle_event(~"done", _, #{id := Id, checking := {published, _}} = S) ->
    ok = pg:leave(book_edits, {date, Id}, self()),
    {ok, S#{checking := none}};
handle_event(_, _, S) -> {ok, S}.

handle_info({Ref, _, {date, Id}, _}, #{ref := Ref, id := Id} = S) ->
    Others = pg:get_members(book_edits, {date, Id}) -- [self()],
    {ok, S#{others := Others =/= []}};
handle_info(_, S) -> {ok, S}.

outputs(#{checking := Value}) -> #{checking => Value}.

render(offline) -> <<>>;
render(#{checking := Checking, others := Others} = S) ->
    {Event, Label, Notice} = case {Checking =/= none, Others} of
        {false, false} -> {~"start", ~"I’ll check the date", ~"No one is checking the date."};
        {false, true} -> {~"start", ~"I’ll check too", ~"Another editor is checking the date."};
        {true, false} -> {~"done", ~"I’m done checking", ~"You’re checking the date."};
        {true, true} -> {~"done", ~"I’m done checking", ~"You and others are checking the date."}
    end,
    zev_html:render(?Form(#{id => ~"date-check", 'data-zev-submit' => Event}, [
        ?Span(#{'aria-live' => ~"polite"}, maps:get(error, S, Notice)),
        ?Button(#{type => ~"submit"}, Label)
    ])).
