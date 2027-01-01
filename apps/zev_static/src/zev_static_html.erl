%% Small markup scanner for exported documents. Never interprets template code.
-module(zev_static_html).
-moduledoc false.
-compile(warn_missing_doc).
-export([map_links/2, inspect/1, inspect/2, matches/2]).
-define(LINKS, [<<"href">>, <<"src">>, <<"poster">>, <<"action">>, ~"formaction", ~"cite", ~"xlink:href"]).
-define(TAG, ~B#<!--.*?-->|<(?:[^>"']|"[^"]*"|'[^']*')*>#).
-define(TOKENS, ~B#<!--.*?-->|(?i:<script\b)(?:[^>"']|"[^"]*"|'[^']*')*>.*?(?i:</script\s*>)|(?i:<style\b)(?:[^>"']|"[^"]*"|'[^']*')*>.*?(?i:</style\s*>)|<(?:[^>"']|"[^"]*"|'[^']*')*>#).

map_links(Html, Fun) ->
    replace(Html, [{At, Size, tag(Tag, Fun)} || {At, Size, Tag} <- tags(Html)]).

tag(Tag, Fun) ->
    Attributes = attributes(Tag),
    Changes = [{At, Size, escape(Fun(decode(Value)))} ||
        {Name, Value, At, Size} <- Attributes,
        is_link(Tag, Name)],
    replace(Tag, Changes).

is_link(Tag, ~"data") ->
    re:run(Tag, ~B#^<object\s#, [caseless, {capture, none}]) =:= match;
is_link(_, Name) -> lists:member(Name, ?LINKS).

inspect(Html) -> inspect(Html, page).

%% A page keeps its CSS in files, where `url(...)` destinations are checked.
%% An HTML asset, such as a self-contained error page, may carry its own
%% styles; they are written as rendered and their destinations are not checked.
inspect(Html, Kind) when Kind =:= page; Kind =:= asset ->
    {Ids, Links} = lists:foldl(fun({_, _, Tag}, Acc) -> inspect_tag(Tag, Kind, Acc) end,
        {[], []}, tags(Html)),
    %% Ids arrive last first; name the first one the document repeats.
    case lists:reverse(Ids) -- lists:usort(Ids) of
        [] -> #{ids => Ids, links => Links};
        [Id | _] -> error({duplicate_html_id, Id})
    end.

inspect_tag(Tag, Kind, {Ids, Links}) ->
    Refused = case Kind of
        page -> ~B#^<(base|style)(\s|/?>)#;
        asset -> ~B#^<base(\s|/?>)#
    end,
    case re:run(Tag, Refused, [caseless, {capture, none}]) of
        match -> error({unsupported_export_element, Tag});
        nomatch -> ok
    end,
    lists:foldl(fun
        ({<<"id">>, Value, _, _}, {I, L}) -> {[decode(Value) | I], L};
        ({<<"style">>, _, _, _}, Acc) when Kind =:= asset -> Acc;
        ({Name, _, _, _}, _) when Name =:= <<"srcset">>; Name =:= ~"imagesrcset"; Name =:= <<"style">> ->
            error({unsupported_export_attribute, Name});
        ({Name, Value, _, _}, {I, L}) ->
            case is_link(Tag, Name) of
                true -> {I, [decode(Value) | L]};
                false -> {I, L}
            end
    end, {Ids, Links}, attributes(Tag)).

%% Share one scan for rewriting and inspection. Comments and script and style
%% contents stay outside the returned spans; only an element's opening tag is inspected.
tags(Html) ->
    lists:filtermap(fun([{At, Size}]) ->
        case binary:part(Html, At, Size) of
            <<"<!--", _/binary>> -> false;
            Token ->
                {match, [{0, TagSize}]} = re:run(Token, ?TAG, [{capture, first, index}]),
                {true, {At, TagSize, binary:part(Token, 0, TagSize)}}
        end
    end, matches(Html, ?TOKENS)).

attributes(Tag) ->
    Pattern = ~B#([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))#,
    [begin
        {At, Size} = hd([Span || {Start, _} = Span <- Values, Start >= 0]),
        {string:lowercase(binary:part(Tag, NameAt, NameSize)),
            binary:part(Tag, At, Size), At, Size}
    end || [_, {NameAt, NameSize} | Values] <- matches(Tag, Pattern)].

%% Without report_errors, a scan that gives up looks like one that found nothing.
matches(Text, Pattern) ->
    case re:run(Text, Pattern, [global, dotall, report_errors, {capture, all, index}]) of
        nomatch -> [];
        {match, Found} -> Found;
        {error, Reason} -> error({export_scan_limit, Reason})
    end.

replace(Text, Changes) -> replace(Text, Changes, 0, []).
replace(Text, [], Offset, Acc) ->
    iolist_to_binary(lists:reverse([binary:part(Text, Offset, byte_size(Text) - Offset) | Acc]));
replace(Text, [{At, Size, Value} | Rest], Offset, Acc) ->
    replace(Text, Rest, At + Size, [Value, binary:part(Text, Offset, At - Offset) | Acc]).

decode(Value) ->
    Pattern = <<"&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);">>,
    replace(Value, [{At, Size, entity(binary:part(Value, NameAt, NameSize))} ||
        [{At, Size}, {NameAt, NameSize}] <- matches(Value, Pattern)]).

entity(<<"amp">>) -> <<"&">>;
entity(<<"lt">>) -> <<"<">>;
entity(<<"gt">>) -> <<">">>;
entity(<<"quot">>) -> <<"\"">>;
entity(<<"apos">>) -> <<"'">>;
entity(<<"#x", Hex/binary>>) -> character(binary_to_integer(Hex, 16));
entity(<<"#", Decimal/binary>>) -> character(binary_to_integer(Decimal)).

%% Browsers read a reference that is not a Unicode character, such as
%% `&#x110000;`, as the replacement character U+FFFD.
character(Code) ->
    case unicode:characters_to_binary([Code]) of
        Text when is_binary(Text) -> Text;
        _ -> <<16#FFFD/utf8>>
    end.

escape(Value) ->
    lists:foldl(fun({From, To}, Text) -> binary:replace(Text, From, To, [global]) end,
        Value, [{<<"&">>, <<"&amp;">>}, {<<"\"">>, <<"&quot;">>},
            {<<"'">>, <<"&#39;">>}, {<<"<">>, <<"&lt;">>}, {<<">">>, <<"&gt;">>}]).
