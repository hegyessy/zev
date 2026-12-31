-module(board).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([children/0, routes/0, mount/1, handle_event/3, handle_info/2, render/1]).

children() ->
    File = filename:join(commons:data_dir(), "board.sqlite"),
    Key = case os:getenv("BOARD_KEY", "") of
        "" ->
            Invite = binary:encode_hex(crypto:strong_rand_bytes(8)),
            io:format("Board editor invitation ~s~n", [Invite]),
            Invite;
        Value -> unicode:characters_to_binary(Value)
    end,
    [#{id => board_store, start => {board_store, start_link, [board_store, File, Key]}}].

routes() ->
    Browser = [zev:browser()],
    [{post, ~"/board/unlock", Browser, fun unlock/1} |
        zev_live:components(?MODULE, [{get, ~"/board", Browser, fun page/1}])].

role(Ctx) -> zev_session:get(board_role, Ctx, reader).

unlock(#{state := #{form := #{~"key" := Key}}}) when is_binary(Key) ->
    case board_store:unlock(Key) of
        true -> zev_session:renew(#{board_role => editor}, zev_http:redirect(~"/board"));
        false -> zev_http:text(403, ~"Invalid board invitation. Return to the board and try again.")
    end;
unlock(_) -> zev_http:text(400, ~"Missing board invitation.").

page(Ctx) ->
    Access = case role(Ctx) of
        editor -> [];
        reader ->
            ?Form(#{id => ~"unlock", action => ~"/board/unlock", method => ~"post"}, [
                ?Label(#{for => ~"key"}, ~"Editor invitation"),
                ?Input(#{id => ~"key", name => ~"key", type => ~"password", required => true,
                         placeholder => ~"Key from the server terminal"}),
                ?Input(#{type => ~"hidden", name => ~"csrf", value => zev_session:token(Ctx)}),
                ?Button(#{type => ~"submit"}, ~"Enable editing")
            ])
    end,
    commons:page(Ctx, board, ~"Fieldwork board", [Access, zev_html:raw(zev_live:component(Ctx))]).

mount(#{live := #{connected := Connected}} = Ctx) ->
    Signal = case Connected of
        true ->
            {ok, Ref, _} = zev_events:subscribe([board_store]),
            Ref;
        false -> undefined
    end,
    {ok, #{role => role(Ctx), signal => Signal, view => board_store:read(),
           notice => ~"", created => 0}}.

handle_info(zev_events_changed, #{signal := Signal} = State) ->
    ok = zev_events:acknowledge(Signal),
    {ok, State#{view := board_store:read()}};
handle_info(_, State) -> {ok, State}.

handle_event(Event, Fields, #{role := Role, created := Created} = State) ->
    Action = action(Event, Fields),
    {Notice, Next} = case board_store:edit(board_store, Role, Action) of
        {ok, Id} when Event =:= ~"create" -> {~"Card added.", Id};
        {ok, _} -> {~"Card moved.", Created};
        {error, conflict} -> {~"Card changed. Check its new position.", Created};
        forbidden -> {~"Read-only access.", Created};
        full -> {~"The board is full.", Created};
        invalid -> {~"Choose a valid move or enter a short card title.", Created};
        {error, _} -> {~"Could not confirm this change. Reload to check.", Created}
    end,
    {ok, State#{notice := Notice, created := Next, view := board_store:read()}}.

action(~"create", #{~"title" := Title}) -> {create, Title};
action(~"move", #{~"id" := Id, ~"rev" := Rev, ~"to" := To})
        when is_binary(Id), byte_size(Id) =< 16, is_binary(Rev) ->
    try {move, binary_to_integer(Id), Rev, To}
    catch error:badarg -> invalid end;
action(_, _) -> invalid.

render(#{view := {Version, Cards}, role := Role, created := Created, notice := Notice}) ->
    Done = length([ok || {_, _, ~"done", _} <- Cards]),
    Count = length(Cards),
    zev_html:render(?Div(#{id => ~"board", 'data-version' => num(Version),
            'data-count' => num(Count), 'data-role' => atom_to_binary(Role)}, [
        ?Div(#{class => ~"progress"}, [
            ?Strong(case Role of editor -> ~"Editor"; reader -> ~"Read only" end),
            zev_html:element(~"progress", #{value => num(Done), max => num(Count),
                'aria-label' => ~"Completed tasks"}, []),
            ?Span([num(Done), ~" of ", num(Count), ~" done"])
        ]),
        new_card(Role, Created),
        ?Div(#{id => ~"notice", role => ~"status"}, Notice),
        ?Div(#{class => ~"lanes"}, [
            lane(Key, Label, Role, [C || {_, _, K, _} = C <- Cards, Key =:= K], Count >= 16)
            || {Key, Label} <- lanes()])
    ])).

lanes() -> [{~"todo", ~"To do"}, {~"doing", ~"In progress"}, {~"done", ~"Done"}].

new_card(reader, _) -> [];
new_card(editor, Created) ->
    ?Form(#{id => ~"new-card", 'data-created' => num(Created), method => ~"post", 'data-zev-submit' => ~"create"}, [
        ?Input(#{id => ~"title", name => ~"title", required => true,
            maxlength => ~"80", 'aria-label' => ~"New card title", placeholder => ~"Add a field task"}),
        ?Button(#{type => ~"submit"}, ~"+ Add card")
    ]).

%% The small board moves every card in one wave. Larger boards usually
%% move only a handful. Keep each lane's scope even when its last card leaves.
lane(Key, Label, Role, Cards, Incremental) ->
    Rows = case Incremental of
        false -> [card(C, Role) || C <- Cards];
        true ->
            Items = [{Id, C} || {Id, _, _, _} = C <- Cards],
            zev_html:raw(zev_live:rows({lane, Key, Role}, Items,
                fun(C) -> zev_html:render(card(C, Role)) end))
    end,
    ?Section(#{id => Key}, [
        ?H2([Label, ?Span(num(length(Cards)))]),
        case Cards of
            [] -> ?P(~"No tasks here yet.");
            _ -> Rows
        end
    ]).

card({Id, Rev, Lane, Title}, Role) ->
    Key = num(Id),
    Actions = case Role of
        reader -> [];
        editor ->
            ?Form(#{id => <<"move-", Key/binary>>, method => ~"post", 'data-zev-submit' => ~"move"}, [
                ?Input(#{type => ~"hidden", name => ~"id", value => Key}),
                ?Input(#{type => ~"hidden", name => ~"rev", value => Rev}),
                [?Button(#{name => ~"to", value => K, type => ~"submit",
                    'aria-label' => <<"Move task ", Key/binary, " to ", Label/binary>>}, [~"→ ", Label])
                    || {K, Label} <- lanes(), K =/= Lane]
            ])
    end,
    ?Article(#{id => <<"task-", Key/binary>>, 'data-id' => Key, 'data-rev' => Rev},
        [?Span([~"TASK ", Key]), ?H3(Title), Actions]).

num(N) -> integer_to_binary(N).
