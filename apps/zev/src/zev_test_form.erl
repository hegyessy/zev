%% A deliberately small reader for server-rendered test forms, not an HTML DOM.
-module(zev_test_form).
-moduledoc false.
-compile(warn_missing_doc).
-export([extract/2, live/3, token/2]).

%% Require well-formed explicit form boundaries and ordinary HTML attributes.
%% Only hidden inputs belong in automatic submissions; callers supply editable
%% values. Disabled fieldsets, external control ownership, and inert templates
%% are rejected rather than partially approximating browser form ownership.
%% Read attribute entities only for form selection and extracted hidden fields,
%% decoding once. Common named entities and semicolon-terminated numeric
%% references are supported; other named references in those values reject.
-doc false.
-spec extract(iodata(), binary()) ->
    #{method := get | post, action := binary(), fields := #{binary() => binary()}}.
extract(Body, Action) when is_binary(Action) -> select(Body, Action);
extract(_, _) -> fail(invalid_action).

-doc false.
live(Body, Id, Attribute) when is_binary(Id), Id =/= <<>> ->
    select(Body, {live, Id, Attribute}).

-doc false.
token(Body, Region) -> select(Body, {region, Region}).

select(Body, Action) ->
    Raw = try iolist_to_binary(Body) catch error:badarg -> fail(invalid_body) end,
    case unicode:characters_to_binary(Raw) of
        Raw -> ok;
        _ -> fail(invalid_utf8)
    end,
    case binary:match(Raw, <<0>>) of
        nomatch -> ok;
        _ -> fail(unsupported_null)
    end,
    %% HTML normalizes source CRLF and CR before tokenizing attributes.
    Html = binary:replace(binary:replace(Raw, <<13, 10>>, <<10>>, [global]),
                          <<13>>, <<10>>, [global]),
    case {Action, scan(Html, Action, none, [])} of
        {_, [Only]} -> Only;
        {{region, _}, []} -> fail(region_not_found);
        {{region, _}, _} -> fail(ambiguous_region);
        {_, []} -> fail(form_not_found);
        _ -> fail(ambiguous_form)
    end.

scan(<<>>, _, none, Forms) -> Forms;
scan(<<>>, _, _, _) -> fail(unclosed_form);
scan(Html, Action, Current, Forms) ->
    case binary:match(Html, <<"<">>) of
        nomatch -> scan(<<>>, Action, Current, Forms);
        {At, 1} ->
            <<_:At/binary, $<, Rest/binary>> = Html,
            scan_tag(Rest, Action, Current, Forms)
    end.

scan_tag(<<"!--", Rest/binary>>, Action, Current, Forms) ->
    scan(after_marker(Rest, <<"-->">>), Action, Current, Forms);
scan_tag(<<$!, Rest/binary>>, Action, Current, Forms) ->
    {_, Tail} = tag(Rest, none, []),
    scan(Tail, Action, Current, Forms);
scan_tag(Rest, Action, Current, Forms) ->
    {Text, Tail} = tag(Rest, none, []),
    case parse_tag(Text) of
        {open, Name, _, _} when Name =:= <<"script">>; Name =:= <<"style">>;
                                   Name =:= <<"textarea">>; Name =:= <<"title">>;
                                   Name =:= <<"iframe">>; Name =:= <<"xmp">>;
                                   Name =:= <<"noembed">>; Name =:= <<"noframes">> ->
            scan(after_raw(Tail, Name), Action, Current, Forms);
        {open, Name, _, _} when Name =:= <<"plaintext">>; Name =:= <<"noscript">> ->
            fail(unsupported_raw_text);
        {open, <<"template">>, _, _} -> fail(unsupported_template);
        {open, ~"div", #{~"data-zev-live" := _, ~"data-zev-region" := Id,
                         ~"data-zev-csrf" := Token}, false} when Action =:= {region, Id} ->
            scan(Tail, Action, Current, [Token | Forms]);
        {open, <<"form">>, Attrs, false} when Current =:= none ->
            scan(Tail, Action, selected(Attrs, Action), Forms);
        {open, <<"form">>, _, _} -> fail(nested_or_self_closing_form);
        {close, <<"form">>} when Current =:= none -> fail(unexpected_form_end);
        {close, <<"form">>} when Current =:= other ->
            scan(Tail, Action, none, Forms);
        {close, <<"form">>} -> scan(Tail, Action, none, [Current | Forms]);
        {open, <<"input">>, Attrs, _} ->
            case maps:is_key(<<"form">>, Attrs) of
                true -> fail(unsupported_form_owner);
                false -> ok
            end,
            Next = case is_map(Current) of
                true -> input(Attrs, Current);
                false -> Current
            end,
            scan(Tail, Action, Next, Forms);
        {open, <<"fieldset">>, Attrs, _} when is_map(Current) ->
            case maps:is_key(<<"disabled">>, Attrs) of
                true -> fail(unsupported_disabled_fieldset);
                false -> scan(Tail, Action, Current, Forms)
            end;
        _ -> scan(Tail, Action, Current, Forms)
    end.

selected(_, {region, _}) -> other;
selected(Attrs, {live, Id, Attribute}) ->
    case entities(maps:get(~"id", Attrs, <<>>)) of
        Id ->
            case entities(maps:get(Attribute, Attrs, <<>>)) of
                <<>> -> fail(missing_live_event);
                Event -> #{event => Event, fields => #{}}
            end;
        _ -> other
    end;
selected(Attrs, Action) ->
    case maps:find(~"action", Attrs) of
        {ok, RawAction} ->
            case entities(RawAction) of
                Action -> form(Attrs, Action);
                _ -> other
            end;
        _ -> other
    end.

form(Attrs, Action) ->
    Method = case lower(entities(maps:get(<<"method">>, Attrs, <<"get">>))) of
        <<"get">> -> get;
        <<"post">> -> post;
        _ -> fail(unsupported_method)
    end,
    case lower(entities(maps:get(<<"enctype">>, Attrs, <<"application/x-www-form-urlencoded">>))) of
        <<"application/x-www-form-urlencoded">> -> ok;
        _ -> fail(unsupported_enctype)
    end,
    #{method => Method, action => Action, fields => #{}}.

input(Attrs, Form = #{fields := Fields}) ->
    case {lower(entities(maps:get(<<"type">>, Attrs, <<"text">>))),
          maps:is_key(<<"disabled">>, Attrs)} of
        {<<"hidden">>, false} ->
            case entities(maps:get(<<"name">>, Attrs, <<>>)) of
                <<>> -> Form;
                Name ->
                    case maps:is_key(Name, Fields) of
                        true -> fail(duplicate_hidden_field);
                        false -> Form#{fields := Fields#{Name => entities(maps:get(<<"value">>, Attrs, <<>>))}}
                    end
            end;
        _ -> Form
    end.

%% Find a tag's actual terminator, including quoted '>' characters.
tag(<<>>, _, _) -> fail(unclosed_tag);
tag(<<$>, Tail/binary>>, none, Acc) -> {list_to_binary(lists:reverse(Acc)), Tail};
tag(<<C, Tail/binary>>, none, Acc) when C =:= $'; C =:= $" ->
    tag(Tail, C, [C | Acc]);
tag(<<C, Tail/binary>>, C, Acc) -> tag(Tail, none, [C | Acc]);
tag(<<C, Tail/binary>>, Quote, Acc) -> tag(Tail, Quote, [C | Acc]).

parse_tag(<<$/, Text/binary>>) ->
    {Name, Rest} = word(Text),
    case {Name, trim(Rest)} of
        {<<>>, _} -> fail(invalid_tag);
        {_, <<>>} -> {close, lower(Name)};
        _ -> fail(invalid_tag)
    end;
parse_tag(Text) ->
    {Name, Rest} = word(Text),
    case Name of <<>> -> fail(invalid_tag); _ -> ok end,
    {Attrs, SelfClose} = attrs(Rest, #{}),
    {open, lower(Name), Attrs, SelfClose}.

attrs(Text, Acc) ->
    case trim(Text) of
        <<>> -> {Acc, false};
        <<$/>> -> {Acc, true};
        Rest ->
            {Name0, Tail0} = word(Rest),
            Name = lower(Name0),
            case Name =:= <<>> orelse maps:is_key(Name, Acc) of
                true -> fail(invalid_or_duplicate_attribute);
                false -> ok
            end,
            {Value, Tail} = case trim(Tail0) of
                <<$=, Following/binary>> -> attr_value(trim(Following));
                Other -> {<<>>, Other}
            end,
            attrs(Tail, Acc#{Name => Value})
    end.

attr_value(<<Quote, Rest/binary>>) when Quote =:= $'; Quote =:= $" ->
    case binary:match(Rest, <<Quote>>) of
        {At, 1} ->
            <<Value:At/binary, Quote, Tail/binary>> = Rest,
            case Tail of
                <<>> -> ok;
                <<C, _/binary>> when C =:= 32; C =:= 9; C =:= 10; C =:= 12;
                                     C =:= 13; C =:= $/ -> ok;
                _ -> fail(invalid_attribute)
            end,
            {Value, Tail};
        nomatch -> fail(unclosed_attribute)
    end;
attr_value(<<>>) -> fail(missing_attribute_value);
attr_value(Text) -> unquoted(Text, []).

unquoted(<<>>, []) -> fail(missing_attribute_value);
unquoted(<<>>, Acc) -> {list_to_binary(lists:reverse(Acc)), <<>>};
unquoted(<<C, _/binary>> = Rest, Acc) when C =:= 32; C =:= 9; C =:= 10;
                                             C =:= 12; C =:= 13 ->
    {list_to_binary(lists:reverse(Acc)), Rest};
unquoted(<<C, _/binary>>, _) when C =:= $'; C =:= $"; C =:= $<;
                                C =:= $=; C =:= $` -> fail(invalid_attribute);
unquoted(<<C, Tail/binary>>, Acc) -> unquoted(Tail, [C | Acc]).

word(Text) -> word(Text, []).
word(<<>>, Acc) -> {list_to_binary(lists:reverse(Acc)), <<>>};
word(<<C, _/binary>> = Rest, Acc) when C =:= 32; C =:= 9; C =:= 10;
                                      C =:= 12; C =:= 13; C =:= $=; C =:= $/ ->
    {list_to_binary(lists:reverse(Acc)), Rest};
word(<<C, _/binary>>, _) when C =:= $'; C =:= $"; C =:= $<; C =:= $` ->
    fail(invalid_attribute);
word(<<C, Tail/binary>>, Acc) -> word(Tail, [C | Acc]).

trim(<<C, Rest/binary>>) when C =:= 32; C =:= 9; C =:= 10; C =:= 12; C =:= 13 ->
    trim(Rest);
trim(Text) -> Text.

lower(Text) -> << <<(lower_char(C))>> || <<C>> <= Text >>.
lower_char(C) when C >= $A, C =< $Z -> C + 32;
lower_char(C) -> C.

after_marker(Text, Marker) ->
    case binary:match(Text, Marker) of
        {At, Size} -> binary:part(Text, At + Size, byte_size(Text) - At - Size);
        nomatch -> fail(unclosed_markup)
    end.

after_raw(Text, Name) ->
    Pattern = <<"</", Name/binary, "[\\t\\n\\f\\r ]*>">>,
    case re:run(Text, Pattern, [caseless, {capture, first, index}]) of
        {match, [{At, Size}]} -> binary:part(Text, At + Size, byte_size(Text) - At - Size);
        nomatch -> fail(unclosed_raw_text)
    end.

entities(Text) -> iolist_to_binary(entities(Text, [])).
entities(<<>>, Acc) -> lists:reverse(Acc);
entities(<<$&, Rest/binary>>, Acc) ->
    case reference(Rest, []) of
        none -> entities(Rest, [<<$&>> | Acc]);
        {Name, Tail} -> entities(Tail, [entity(Name) | Acc])
    end;
entities(<<C, Rest/binary>>, Acc) -> entities(Rest, [<<C>> | Acc]).

reference(<<$;, Tail/binary>>, Acc) when Acc =/= [] ->
    {list_to_binary(lists:reverse(Acc)), Tail};
reference(<<C, Tail/binary>>, Acc) when C >= $a, C =< $z;
                                          C >= $A, C =< $Z;
                                          C >= $0, C =< $9; C =:= $# ->
    reference(Tail, [C | Acc]);
reference(_, []) -> none;
reference(<<$=, _/binary>>, Acc) ->
    case lists:last(Acc) of
        $# -> fail(unterminated_entity);
        _ -> none
    end;
reference(_, _) -> fail(unterminated_entity).

entity(<<"amp">>) -> <<"&">>;
entity(<<"lt">>) -> <<"<">>;
entity(<<"gt">>) -> <<">">>;
entity(<<"quot">>) -> <<"\"">>;
entity(<<"apos">>) -> <<"'">>;
entity(<<"nbsp">>) -> <<194, 160>>;
entity(<<$#, $x, Digits/binary>>) -> numeric(Digits, 16);
entity(<<$#, $X, Digits/binary>>) -> numeric(Digits, 16);
entity(<<$#, Digits/binary>>) -> numeric(Digits, 10);
entity(_) -> fail(unsupported_entity).

numeric(Digits, Base) ->
    %% binary_to_integer also accepts signs; HTML numeric references do not.
    Valid = byte_size(Digits) > 0 andalso lists:all(fun(C) ->
        (C >= $0 andalso C =< $9) orelse
        (Base =:= 16 andalso ((C >= $a andalso C =< $f) orelse
                             (C >= $A andalso C =< $F)))
    end, binary_to_list(Digits)),
    case Valid of false -> fail(invalid_entity); true -> ok end,
    Codepoint = binary_to_integer(Digits, Base),
    %% Control replacement tables differ from Unicode; reject those references
    %% rather than silently returning a value a browser would replace.
    case Codepoint > 0 andalso Codepoint =< 16#10ffff andalso
         not (Codepoint >= 16#d800 andalso Codepoint =< 16#dfff) andalso
         not (Codepoint >= 16#80 andalso Codepoint =< 16#9f) of
        true -> unicode:characters_to_binary([Codepoint]);
        false -> fail(invalid_entity)
    end.

fail(Reason) -> error({invalid_test_form, Reason}).
