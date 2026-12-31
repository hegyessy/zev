%% Mork's extended autolinks also match www. and can consume Markdown
%% destinations. Match parsed prose and leave URL checks to the document adapter.
-module(zev_markdown_links).
-moduledoc false.
-compile(warn_missing_doc).
-export([linkify/4]).

-doc false.
linkify(Blocks, Trusted, Link, IsEntity) ->
    %% Raw tags can span Markdown blocks. Avoid guessing where an authored
    %% anchor ends or interpreting arbitrary HTML in a trusted document.
    case Trusted andalso has_html(Blocks) of
        true -> Blocks;
        false -> linkify(Blocks, Link, IsEntity)
    end.

has_html({raw_html, _}) -> true;
has_html({html_block, _}) -> true;
has_html(Node) when is_tuple(Node) -> has_html(tuple_to_list(Node));
has_html(List) when is_list(List) -> lists:any(fun has_html/1, List);
has_html(_) -> false.

linkify(Blocks, Link, IsEntity) ->
    {ok, Candidate} = re:compile(
        ~B'(?<![^\s(])(?<!\]\()https?://[^\s<>"\x60\[\]{}]++(?![\[{])', [unicode, ucp]),
    {ok, Address} = re:compile(~"""
        ^https?://
        (?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}
        (?::([0-9]{1,5}))?(?:[/?#]|$)
        """, [extended, caseless]),
    walk(Blocks, {Candidate, Address, Link, IsEntity}).

walk({Tag, _, _} = Node, _) when Tag =:= full_link; Tag =:= ref_link;
        Tag =:= full_image; Tag =:= ref_image -> Node;
walk(Node, Patterns) when is_tuple(Node) ->
    list_to_tuple([walk(V, Patterns) || V <- tuple_to_list(Node)]);
walk([{text, Text} | Rest], Patterns) ->
    {Prose, Tail} = prose(Rest, [Text]),
    links(Prose, Tail, Patterns) ++ walk(Tail, Patterns);
walk([Node | Rest], Patterns) -> [walk(Node, Patterns) | walk(Rest, Patterns)];
walk(Value, _) -> Value.

%% Unpaired emphasis delimiters are literal text, e.g. the _ in a_b.
prose([{delim, Style, N, _, _} | Tail], Acc) ->
    prose(Tail, [binary:copy(Style, N) | Acc]);
prose([{text, Text} | Tail], Acc) -> prose(Tail, [Text | Acc]);
prose(Tail, [Text]) -> {Text, Tail};
prose(Tail, Acc) -> {iolist_to_binary(lists:reverse(Acc)), Tail}.

links(Text, Tail, {Candidate, _, _, _} = Patterns) ->
    case re:run(Text, Candidate, [global]) of
        nomatch -> text(Text);
        {match, Matches} -> links(Matches, Text, 0, Tail, Patterns)
    end.

links([], Text, Start, _, _) -> text(binary:part(Text, Start, byte_size(Text) - Start));
links([[{Pos, Len}] | Rest], Text, Start, Tail, {_, Address, Link, IsEntity} = Patterns) ->
    Url = trim(binary:part(Text, Pos, Len), IsEntity),
    End = Pos + byte_size(Url),
    %% Markdown may split a path like /__init__.py into formatted nodes.
    %% Never turn just the part before that split into a link.
    Boundary = End < byte_size(Text) orelse Tail =:= [] orelse
        hd(Tail) =:= soft_break orelse hd(Tail) =:= hard_break,
    case Boundary andalso valid(Url, Address) of
        true -> text(binary:part(Text, Start, Pos - Start)) ++
            [Link(Url) | links(Rest, Text, End, Tail, Patterns)];
        false -> links(Rest, Text, Start, Tail, Patterns)
    end.

text(<<>>) -> [];
text(Text) -> [{text, Text}].

valid(Url, Address) ->
    case re:run(Url, Address, [{capture, [1], binary}]) of
        {match, [Port]} ->
            (Port =:= <<>> orelse binary_to_integer(Port) =< 65535) andalso
                re:run(Url, ~B'%(?![0-9a-fA-F]{2})|[\\\x00-\x1f\x7f]') =:= nomatch;
        nomatch -> false
    end.

trim(Match, IsEntity) ->
    End = balanced(Match, binary:matches(Match, [<<"(">>, <<")">>]), 0),
    Url = string:trim(binary:part(Match, 0, End), trailing, ".,;:!?'"),
    Size = byte_size(Url),
    %% Keep the semicolon that terminates an entity in the link label.
    case Match of
        <<_:Size/binary, $;, _/binary>> ->
            case re:run(Url, ~B'&(?:#[xX]?)?[a-zA-Z0-9]+$', [{capture, first, binary}]) of
                nomatch -> Url;
                {match, [Name]} ->
                    case IsEntity(<<Name/binary, $;>>) of
                        true -> <<Url/binary, $;>>;
                        false -> Url
                    end
            end;
        _ -> Url
    end.

balanced(Url, [{Pos, _} | Rest], Depth) ->
    case binary:at(Url, Pos) of
        $( -> balanced(Url, Rest, Depth + 1);
        $) when Depth =:= 0 -> Pos;
        $) -> balanced(Url, Rest, Depth - 1)
    end;
balanced(Url, [], 0) -> byte_size(Url);
balanced(_, [], _) -> 0.
