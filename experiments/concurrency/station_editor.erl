-module(station_editor).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([edit/1, update/1, apply_edit/2, mount/1, handle_event/3, handle_info/2, render/1, preview/1, advance/4]).

edit(#{request := #{path := Path}} = Ctx) ->
    Title = case Path of ~"/" -> ~"Survey notes"; _ -> ~"Field log" end,
    Editor = ?Div([
        ?Label(#{for => ~"draft"}, ~"Shared Markdown"),
        ?Div(#{class => ~"pad"}, [
            ?Textarea(#{id => ~"draft", rows => ~"11", cols => ~"26", disabled => true}, ~""),
            ?Div(#{id => ~"overlay", 'aria-hidden' => ~"true"}, [
                ?Div(#{id => ~"mirror"}, []), ?Div(#{id => ~"marks"}, [])
            ])
        ]),
        ?P(#{id => ~"people"}, []),
        ?P(#{id => ~"sync", role => ~"status"}, ~"Starting editor…"),
        ?P(#{class => ~"hint"}, ~"Use # for a heading, ## for a subheading and - for a list. Up to 4,096 characters and 256 lines.")
    ]),
    station:page(Ctx, 200, Title, ?Div(#{class => ~"spread"}, [
        Editor, ?Div([?Section(#{id => ~"preview"}, [?Strong([]), ?Article([])]),
                zev_html:raw(zev_live:component(Ctx))])])).

update(Ctx) ->
    case zev_http:json_body(Ctx) of
        {ok, #{~"epoch" := Epoch, ~"version" := Version, ~"parts" := Parts}}
                when is_binary(Epoch), is_integer(Version), is_list(Parts), length(Parts) =< 4096 ->
            submit(Ctx, Epoch, Version, Parts);
        {ok, #{~"epoch" := Epoch, ~"version" := Version, ~"before" := Before,
               ~"remove" := Remove, ~"insert" := Text}}
                when is_binary(Epoch), is_integer(Version), Version > 0,
                     is_integer(Before), Before >= 0, is_binary(Text), byte_size(Text) =< 4 * 4096,
                     is_list(Remove), Remove =/= [], length(Remove) =< 4096 ->
            submit(Ctx, Epoch, Version, {replace, Before, Remove, Text});
        {ok, #{~"remove" := _}} -> zev_http:text(400, ~"Invalid replacement.");
        {ok, #{~"epoch" := Epoch, ~"version" := Version, ~"before" := Before, ~"insert" := Text}}
                when is_binary(Epoch), is_integer(Version), Version > 0,
                     is_integer(Before), Before >= 0, is_binary(Text), byte_size(Text) > 0,
                     byte_size(Text) =< 4 * 4096 ->
            submit(Ctx, Epoch, Version, {insert, Before, Text});
        {error, Code} -> zev_http:text(Code, ~"Invalid request.");
        _ -> zev_http:text(400, ~"Invalid edit.")
    end.

submit(Ctx, Epoch, Version, Edit) ->
    case station_room:edit(room(Ctx), Epoch, Version, Edit) of
        {ok, Note} -> zev_http:json(Note);
        {conflict, Latest} -> zev_http:json(409, Latest);
        invalid -> zev_http:text(422, ~"Invalid or oversized edit.")
    end.

%% The right edge of a gap stays put as writers insert before it.
%% Zero denotes the end of the note. Never guess when an anchor disappeared.
apply_edit(#{ids := Ids} = Note, {insert, 0, Text}) ->
    apply_edit(Note, Ids ++ [Text]);
apply_edit(#{ids := Ids} = Note, {insert, Before, Text}) ->
    case lists:splitwith(fun(Id) -> Id =/= Before end, Ids) of
        {_, []} -> conflict;
        {Left, Right} -> apply_edit(Note, Left ++ [Text | Right])
    end;
%% Remove only the named IDs, never text inserted between them by peers.
%% An overlap or missing right edge must go through the browser's merge.
apply_edit(#{ids := Ids} = Note, {replace, Before, Remove, Text}) ->
    case lists:all(fun is_integer/1, Remove) andalso cut(Ids, Before, Remove, []) of
        {Left, Right} ->
            Tail = case Text of ~"" -> Right; _ -> [Text | Right] end,
            apply_edit(Note, lists:reverse(Left, Tail));
        _ -> conflict
    end;
%% A part is either a retained character ID or new UTF-8 text. Require
%% retained IDs to be a subsequence, so they cannot be duplicated or forged.
apply_edit(#{version := V, text := Text, ids := Ids} = Note, Parts) ->
    Old = lists:zip(Ids, unicode:characters_to_list(Text)),
    try retain(Parts, Old, []) of
        Chars when length(Chars) =< 4096 ->
            {Keys, Values} = lists:unzip(Chars),
            Bin = unicode:characters_to_binary(Values),
            case binary:match(Bin, [<<0>>, ~"\r"]) =:= nomatch andalso
                    length(binary:matches(Bin, ~"\n")) < 256 of
                true -> {ok, Note#{version := V + 1, text := Bin, ids := Keys}};
                false -> invalid
            end;
        _ -> invalid
    catch throw:invalid -> invalid end.

cut([], 0, [], Acc) -> {Acc, []};
cut([Before | _] = Right, Before, [], Acc) -> {Acc, Right};
cut([Before | _], Before, _, _) -> conflict;
cut([Id | Rest], Before, [Id | More], Acc) -> cut(Rest, Before, More, Acc);
cut([Id | Rest], Before, Remove, Acc) -> cut(Rest, Before, Remove, [Id | Acc]);
cut([], _, _, _) -> conflict.

retain([], _, Acc) -> lists:reverse(Acc);
retain([S | Rest], Old, Acc) when is_binary(S), byte_size(S) > 0 ->
    New = [{erlang:unique_integer([positive]), C} || <<C/utf8>> <= S],
    retain(Rest, Old, lists:reverse(New, Acc));
retain([Id | Rest], [{Id, _} = Pair | Old], Acc) -> retain(Rest, Old, [Pair | Acc]);
retain([Id | _] = Parts, [_ | Old], Acc) when is_integer(Id) -> retain(Parts, Old, Acc);
retain(_, _, _) -> throw(invalid).

room(#{request := #{path := ~"/"}}) -> station_notes;
room(#{request := #{path := ~"/log"}}) -> station_log.

mount(Ctx) ->
    Room = room(Ctx),
    Signal = station_room:subscribe(Room, Ctx),
    Guest = erlang:unique_integer([positive, monotonic]),
    View = case Signal of
        undefined -> {preview(station_room:snapshot(Room)), []};
        _ -> station_room:read(Room)
    end,
    {ok, {Room, Signal, Guest, View}}.

handle_event(~"cursor", #{~"position" := Json}, {Room, _, Guest, _} = State)
        when is_binary(Json), byte_size(Json) =< 48 ->
    case catch json:decode(Json) of
        [A, B] when is_integer(A), A >= 0, A =< 9007199254740991,
                    is_integer(B), B >= 0, B =< 9007199254740991 ->
            ok = station_room:cursor(Room, Guest, [A, B]);
        _ -> ok
    end,
    {ok, State};
handle_event(_, _, State) -> {ok, State}.

handle_info(zev_events_changed, {Room, Signal, Guest, _}) ->
    ok = zev_events:acknowledge(Signal),
    {ok, {Room, Signal, Guest, station_room:read(Room)}};
handle_info(_, State) -> {ok, State}.

render({_, _, Guest, {{Html, _, Changes}, Cursors}}) ->
    %% The ordinary Live change queue keeps only the latest pending position.
    [Html, Changes, zev_html:render(?Form(#{hidden => ~"hidden", id => ~"presence",
        'data-zev-change' => ~"cursor", 'data-guest' => integer_to_binary(Guest),
        'data-cursors' => iolist_to_binary(json:encode(Cursors))},
        ?Input(#{id => ~"position", name => ~"position", type => ~"text"})))].

%% The prefix is a self-contained checkpoint. Appending inserts just before
%% presence lets the ordinary Live splice skip the unchanged note. Rebuild
%% on deletion so a new reader never receives text that has been removed.
preview(#{version := Version} = Note) ->
    Html = zev_html:render(?Div(#{hidden => ~"hidden", 'data-version' => integer_to_binary(Version),
        'data-note' => iolist_to_binary(json:encode(Note))}, [])),
    {iolist_to_binary(Html), ~"", ~""}.

advance({insert, Before, Text}, #{ids := Old}, #{ids := Ids} = Next, {Html, Log, _}) ->
    End = case Before of
        0 -> length(Ids);
        _ -> index_of(Before, Ids, 0)
    end,
    Count = length(Ids) - length(Old),
    Added = lists:sublist(Ids, End - Count + 1, Count),
    Entry = json:encode([End - Count, Text, Added]),
    Entries = case Log of
        ~"" -> iolist_to_binary(Entry);
        _ -> iolist_to_binary([Log, $,, Entry])
    end,
    case byte_size(Entries) =< 8192 of
        true ->
            Changes = zev_html:render(?Div(#{hidden => ~"hidden",
                'data-inserts' => <<$[, Entries/binary, $]>>}, [])),
            {Html, Entries, iolist_to_binary(Changes)};
        false -> preview(Next)
    end;
advance(_, _, Next, _) -> preview(Next).

index_of(Id, [Id | _], N) -> N;
index_of(Id, [_ | Rest], N) -> index_of(Id, Rest, N + 1).
