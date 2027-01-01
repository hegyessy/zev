-module(cards).
-moduledoc false.
-behaviour(zev_app).
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([config/0, children/0, routes/0, mount/1, handle_event/3, handle_info/2, render/1]).

config() ->
    Port = list_to_integer(os:getenv("PORT", "4498")),
    Origin = <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>,
    #{ip => {127,0,0,1}, port => Port, request_log => false, views => false,
      max_connections => 48, max_body_bytes => 262144, body_timeout_ms => 5000,
      static => #{include => [fun zev_live:assets/0, fun assets/0]},
      sessions => #{store => memory, origin => Origin, development_http => true}}.

assets() ->
    {ok, Script} = file:read_file("experiments/cards/upload.js"),
    {ok, History} = file:read_file("experiments/cards/history.js"),
    #{~"upload.js" => Script, ~"history.js" => History}.

children() ->
    [#{id => M, start => {M, start_link, []}} || M <- [card_room, trail_data]].

routes() ->
    Browser = [zev:browser()],
    trail_board:routes() ++ [{post, ~"/upload", Browser, fun upload/1},
     {get, ~"/note", Browser, fun download/1} | zev_live:components(?MODULE, [{get, ~"/", Browser, fun page/1}])].

private(Response) -> zev_http:header(~"cache-control", ~"no-store", Response).

download(#{request := #{headers := H}}) ->
    case card_room:call({read, maps:get(~"x-download", H, <<>>), number(H, ~"x-bytes")}) of
        {ok, Bytes} ->
            private(zev_http:response(200, #{~"content-type" => ~"application/octet-stream",
                ~"content-disposition" => ~"attachment", ~"x-content-type-options" => ~"nosniff"}, Bytes));
        _ -> zev_http:text(409, ~"Attachment changed.")
    end.

page(Ctx) ->
    {ok, Max} = application:get_env(cards, max_mib),
    {ok, Style} = file:read_file("experiments/cards/cards.css"),
    Tree = ?Html(#{lang => ~"en"}, [
        ?Head([?Meta(#{charset => ~"utf-8"}),
            ?Meta(#{name => ~"viewport", content => ~"width=device-width, initial-scale=1"}),
            ?Title(~"Field notes · Trail crew"), ?Style(Style),
            [?Script(#{src => zev_assets:url(Ctx, Name), defer => true}, [])
                || Name <- [~"zev-live.js", ~"upload.js"]]]),
        ?Body(?Main([
            ?Header([?Strong(~"Trail crew"), ?Span(~"Shared fieldwork")]),
            ?Section([?Span(#{class => ~"index"}, ~"FIELD CARD   /   01"), zev_html:raw(zev_live:component(Ctx))]),
            ?Section([?H2(~"Attach a file"),
                ?P(#{id => ~"help"}, [~"Text, PDF, JPEG or PNG · Up to ", integer_to_binary(Max), ~" MiB. Replaces the current file."]),
                ?Input(#{id => ~"file", type => ~"file", accept => ~".txt,.jpg,.jpeg,.pdf,.png",
                    'data-mib' => integer_to_binary(Max),
                    'aria-label' => ~"Field notes", 'aria-describedby' => ~"help"}),
                zev_html:element(~"progress", #{id => ~"meter", max => ~"100", value => ~"0",
                    'aria-label' => ~"Bytes received"}, []),
                ?P(#{id => ~"feedback", role => ~"status", 'aria-live' => ~"polite"}, ~"Choose a file to begin."),
                ?Div([?Button(#{id => ~"send", type => ~"button", disabled => true}, ~"Attach file"),
                    ?Button(#{id => ~"cancel", type => ~"button", disabled => true}, ~"Cancel")])])
        ]))
    ]),
    private(zev_http:html(200, zev_html:render(?Document(Tree)))).

mount(#{live := #{connected := Connected}} = Ctx) ->
    {Key, Signal, Room} = case Connected of
        true ->
            {ok, Ref, _} = zev_events:subscribe([card]),
            Monitor = monitor(process, card_room),
            {card_room:call({watch, zev_session:token(Ctx)}), Ref, Monitor};
        false -> {~"", undefined, undefined}
    end,
    {ok, #{key => Key, signal => Signal, room => Room, view => card_room:call(view)}}.

%% A restarted room has no record of this component's upload key.
handle_info({'DOWN', Ref, process, _, _}, #{room := Ref}) -> exit(room_restarted);
handle_info(zev_events_changed, #{signal := Ref} = State) ->
    ok = zev_events:acknowledge(Ref),
    {ok, State#{view := card_room:call(view)}};
handle_info(_, State) -> {ok, State}.

handle_event(~"rename", #{~"title" := Title}, State)
        when is_binary(Title), byte_size(Title) > 0, byte_size(Title) =< 320 ->
    card_room:call({rename, Title}),
    {ok, State#{view := card_room:call(view)}};
handle_event(_, _, State) -> {ok, State}.

render(#{key := Key, view := #{title := Title, bytes := Bytes, version := V, open := Open} = View}) ->
    zev_html:render(?Div(#{id => ~"card", 'data-key' => Key, 'data-open' => atom_to_binary(Open)}, [
        ?H1(#{id => ~"title"}, Title),
        case Bytes of
            0 -> ?P(~"No file attached");
            _ -> ?P(?Button(#{id => ~"download", type => ~"button", 'data-kind' => maps:get(kind, View),
                    'data-download' => maps:get(download, View), 'data-size' => integer_to_binary(Bytes)},
                [~"Download · v", integer_to_binary(V), ~" · ", integer_to_binary(Bytes), ~" bytes"]))
        end,
        ?Form(#{id => ~"rename", method => ~"post", 'data-zev-submit' => ~"rename"}, [
            ?Label(#{for => ~"draft"}, ~"Edit card title"),
            ?Div([?Input(#{id => ~"draft", name => ~"title", required => true, maxlength => ~"80",
                placeholder => ~"Enter a new title"}),
                ?Button(#{type => ~"submit", disabled => not Open}, ~"Save")])]),
        case Open of true -> []; false -> ?P(~"Editing paused") end
    ])).

upload(#{request := #{headers := H, body := Body}} = Ctx) ->
    Key = maps:get(~"x-card", H, <<>>),
    Id = maps:get(~"x-transfer", H, <<>>),
    Op = case maps:get(~"x-action", H, undefined) of
        ~"start" -> {start, number(H, ~"x-bytes"), maps:get(~"x-kind", H, <<>>)};
        ~"chunk" -> {Id, {chunk, number(H, ~"x-bytes"), Body}};
        ~"finish" -> {Id, {finish, zev_session:guard(Ctx)}};
        ~"cancel" -> {Id, cancel};
        _ -> {~"", invalid}
    end,
    case card_room:call({upload, Key, zev_session:token(Ctx), Op}) of
        {ok, Map} -> zev_http:json(Map);
        denied -> zev_http:json(403, #{error => denied});
        unavailable -> zev_http:json(503, #{error => unavailable});
        busy -> zev_http:json(429, #{error => busy});
        invalid -> zev_http:json(422, #{error => invalid})
    end.

number(Headers, Key) ->
    case maps:get(Key, Headers, <<>>) of
        N when byte_size(N) =< 16 -> try binary_to_integer(N) catch error:badarg -> -1 end;
        _ -> -1
    end.
