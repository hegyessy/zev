-module(trail_board).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([routes/0, mount/1, handle_info/2, handle_event/3, render/1]).

routes() ->
    zev_live:components(#{~"browse" => ?MODULE, ~"memo" => ?MODULE},
        [{get, ~"/board", [zev:browser()], fun page/1}]).

path(#{request := #{query_string := <<>>}}) -> ~"/board";
path(#{request := #{query_string := Query}}) -> <<"/board?", Query/binary>>.

page(Ctx) ->
    View = trail_data:call({read, path(Ctx)}),
    Code = case View of denied -> 403; invalid -> 400; missing -> 404; _ -> 200 end,
    {ok, Style} = file:read_file("experiments/cards/cards.css"),
    {ok, Extra} = file:read_file("experiments/cards/board.css"),
    Tree = ?Html(#{lang => ~"en"}, [
        ?Head([?Meta(#{charset => ~"utf-8"}),
            ?Meta(#{name => ~"viewport", content => ~"width=device-width, initial-scale=1"}),
            ?Title([title(View), ~" · Trail crew"]), ?Style([Style, Extra]),
            [?Script(#{src => zev_assets:url(Ctx, Name), defer => true}, [])
                || Name <- [~"history.js", ~"zev-live.js"]]]),
        ?Body(?Main([
            ?Header([?Strong(~"Trail crew"), ?A(#{href => ~"/"}, ~"Attachment demo")]),
            ?Div(#{id => ~"route-status", role => ~"status"}, []),
            ?Div(#{id => ~"selection"}, selection(View)),
            ?Div(#{hidden => ~"hidden"}, zev_html:raw(zev_live:component(Ctx, ~"browse"))),
            zev_html:raw(zev_live:component(Ctx, ~"memo"))
        ]))
    ]),
    zev_http:header(~"cache-control", ~"no-store", zev_http:html(Code, zev_html:render(?Document(Tree)))).

mount(#{live := #{connected := Connected, region := Region}} = Ctx) ->
    Signal = case Connected of
        true -> {ok, Ref, _} = zev_events:subscribe([trails]), Ref;
        false -> undefined
    end,
    refresh(#{region => Region, signal => Signal, path => path(Ctx), stamp => ~""}).

refresh(#{region := ~"browse", path := Path} = S) ->
    {ok, S#{view => trail_data:call({read, Path})}};
refresh(S) -> {ok, S#{view => trail_data:call(note)}}.

handle_info(zev_events_changed, #{signal := Ref} = S) ->
    ok = zev_events:acknowledge(Ref),
    refresh(S);
handle_info(_, S) -> {ok, S}.

handle_event(~"select", #{~"target" := <<Stamp:36/binary, Path/binary>>}, #{region := ~"browse"} = S)
        when byte_size(Path) =< 32 ->
    refresh(S#{path := Path, stamp := Stamp});
handle_event(~"save", #{~"note" := Note}, #{region := ~"memo"} = S)
        when is_binary(Note), byte_size(Note) > 0, byte_size(Note) =< 480 ->
    trail_data:call({save, Note}),
    refresh(S);
handle_event(_, _, S) -> refresh(S).

render(#{region := ~"browse", stamp := Stamp, view := View}) ->
    zev_html:render(?Div([
        ?Form(#{id => ~"route", 'data-zev-change' => ~"select"}, [
            ?Input(#{name => ~"target", id => ~"target", type => ~"text"})]),
        ?Div(#{id => ~"result", 'data-stamp' => Stamp,
            'data-denied' => atom_to_binary(View =:= denied)}, selection(View))
    ]));
render(#{view := denied}) -> zev_html:render(?P(~"Editing unavailable."));
render(#{signal := Signal, view := #{saves := Saves, note := Note}}) ->
    zev_html:render(?Section([
        ?H2(~"Crew memo"),
        ?P(#{id => ~"saved", 'data-count' => integer_to_binary(Saves)},
            case Note of ~"" -> ~"Shared across all cards."; _ -> Note end),
        case Signal of
            undefined -> ?P(~"Connect to Live to edit the memo.");
            _ ->
                ?Form(#{id => ~"memo", 'data-zev-submit' => ~"save", method => ~"post"}, [
                    ?Label(#{for => ~"message"}, ~"Edit memo"),
                    ?Div([?Input(#{id => ~"message", name => ~"note", required => true, maxlength => ~"120"}),
                        ?Button(#{type => ~"submit"}, ~"Save")])])
        end
    ])).

title({list, ~"All", _}) -> ~"Trail board";
title({list, Name, _}) -> <<Name/binary, " cards">>;
title({detail, {_, _, Name, _}}) -> Name;
title(missing) -> ~"Card removed";
title(denied) -> ~"Access ended";
title(invalid) -> ~"Unknown destination".

selection(View) ->
    ?Section([?H1(#{tabindex => ~"-1"}, title(View)), body(View)]).

body({list, Selected, Cards}) ->
    [?Nav(#{'aria-label' => ~"Status"}, [
        ?A(#{href => Path, 'data-route' => ~"replace",
             'aria-current' => case Selected of Label -> ~"page"; _ -> ~"false" end}, Label)
        || {Label, Path} <- [{~"All", ~"/board"}, {~"Open", ~"/board?filter=open"},
                            {~"Done", ~"/board?filter=done"}]]),
     ?Ul([?Li(?A(#{href => <<"/board?card=", Id/binary>>, 'data-route' => ~"push"},
            [?Strong(Name), ?Span(#{class => atom_to_binary(State)}, atom_to_binary(State))]))
        || {Id, State, Name, _} <- Cards])];
body({detail, {Id, State, _, Detail}}) ->
    [?Span(#{class => ~"index"}, [~"CARD 0", Id, ~" / ", atom_to_binary(State)]), ?P(Detail), home()];
body(denied) -> ?P(~"You no longer have access to this board.");
body(_) -> home().

home() -> ?A(#{href => ~"/board", 'data-route' => ~"push"}, ~"All cards").
