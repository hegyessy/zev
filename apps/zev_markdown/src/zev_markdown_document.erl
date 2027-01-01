%% Parser-specific details stay private to this adapter. Use only Mork's public
%% document model and renderer, including for decoded title and URL text.
-module(zev_markdown_document).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("mork/include/mork@document_Document.hrl").
-export([compile/2]).

-doc false.
compile(Source, Settings) ->
    Options = mork:tables(mork:footnotes(mork:configure(), false), true),
    Doc = {document, _, Blocks, _, _} = mork:parse_with_options(Options, Source),
    Trusted = maps:get(trusted_html, Settings, false),
    Context = text_context(Source, Trusted, Options),
    Title = first_title(Blocks, Context),
    Safe = policy(Doc, Context),
    {Prepared, _} = headings(Safe, #{}, Context),
    Linked = case maps:get(linkify, Settings, false) of
        false -> Prepared;
        true ->
            Link = fun(Url) -> bare_link(Url, Context) end,
            IsEntity = fun(Name) -> plain(Name, Context) =/= Name end,
            LinkedBlocks = zev_markdown_links:linkify(Prepared#document.blocks, Trusted, Link, IsEntity),
            Prepared#document{blocks = LinkedBlocks}
    end,
    #{html => mork:to_html(Linked), metadata => Title}.

%% Preserve encoded delimiters such as %2F and %26. Mork normalizes autolink
%% destinations. Its inline HTML element expects both fields already escaped.
bare_link(Uri, Context) ->
    %% The matcher excludes backslashes. Only entity references might
    %% still need the Markdown text renderer before the shared URL check.
    Text = case binary:match(Uri, <<"&">>) of
        nomatch -> Uri;
        _ -> plain(Uri, Context)
    end,
    try check_url(Text) of
        _ ->
            Href = uri_string:quote(Text, ":/?#@!$&'()*+,;=%"),
            {inline_html, ~"a", #{~"href" => zev_view:escape(Href)}, [{text, zev_view:escape(Text)}]}
    catch
        error:{invalid_markdown_url, _} -> {text, Uri}
    end.

policy({html_block, Raw}, #{trusted := false}) -> {html_block, zev_view:escape(Raw)};
policy({raw_html, Raw}, #{trusted := false}) -> {raw_html, zev_view:escape(Raw)};
policy({html_block, _} = Node, _) -> Node;
policy({raw_html, _} = Node, _) -> Node;
%% Code is literal, including entities and backslashes. Only its language label
%% is interpreted by the parser's attribute serializer.
policy({code_span, _} = Node, _) -> Node;
policy({code, Lang, Text}, Context) -> {code, policy(Lang, Context), Text};
policy({link_data, Destination, Title}, Context) ->
    {link_data, destination(Destination, Context), policy(Title, Context)};
policy({autolink, Uri, Label}, Context) ->
    check_url(plain(Uri, Context)),
    {autolink, aliases(Uri), policy(Label, Context)};
policy(Tuple, Context) when is_tuple(Tuple) ->
    list_to_tuple([policy(V, Context) || V <- tuple_to_list(Tuple)]);
policy(List, Context) when is_list(List) -> [policy(V, Context) || V <- List];
policy(Map, Context) when is_map(Map) -> maps:map(fun(_, V) -> policy(V, Context) end, Map);
policy(Bin, _) when is_binary(Bin) -> aliases(Bin);
policy(Value, _) -> Value.

%% Mork emits some named references as raw delimiters. Use its escaped
%% spellings, retaining the combining stroke on the two variants.
%% The test suite checks every name in the pinned dependency on upgrade.
aliases(Bin) ->
    case binary:match(Bin, ~"&") of
        nomatch -> Bin;
        _ -> re:replace(Bin, ~B'\\&|&(?:LT|GT|QUOT|AMP|nvlt|nvgt);',
            fun alias/2, [global, {return, binary}])
    end.

alias(~"&LT;", _) -> ~"&lt;";
alias(~"&GT;", _) -> ~"&gt;";
alias(~"&QUOT;", _) -> ~"&quot;";
alias(~"&AMP;", _) -> ~"&amp;";
alias(~"&nvlt;", _) -> <<"&lt;", 16#20D2/utf8>>;
alias(~"&nvgt;", _) -> <<"&gt;", 16#20D2/utf8>>;
alias(Escaped, _) -> Escaped.

destination({anchor, _} = Anchor, Context) -> policy(Anchor, Context);
destination({Kind, Uri}, Context) ->
    Text = plain(Uri, Context),
    Decoded = check_url(Text),
    %% Mork stops decoding a destination at a % that starts no escape, then
    %% writes every %20 in it as %2520. Hand it the checked destination with
    %% each character spelled out, so that only the stray % becomes %25.
    Stray = binary:match(Text, ~"%") =/= nomatch andalso
        re:run(Text, ~B/%(?![0-9a-fA-F]{2})/, [{capture, none}]) =:= match,
    case Stray of
        true -> {Kind, uri_string:quote(Decoded)};
        false -> {Kind, aliases(Uri)}
    end.

%% Checks the destination as Mork decodes it and returns that: each %XX
%% escape as its byte, any other % as text.
check_url(Text) ->
    Decoded = case binary:match(Text, ~"%") of
        nomatch -> Text;
        _ -> percent_decode(Text)
    end,
    Compact = re:replace(Decoded, ~B/[\x00-\x20\x7f]/, <<>>, [global, {return, binary}]),
    case re:run(Compact, <<"^([^/?#]*):">>, [{capture, [1], binary}]) of
        nomatch -> Decoded;
        {match, [Scheme]} ->
            case lists:member(string:lowercase(Scheme), [<<"http">>, <<"https">>, <<"mailto">>]) of
                true -> Decoded;
                false -> error(unsafe_markdown_url)
            end
    end.

percent_decode(Text) ->
    Decoded = re:replace(Text, ~B/%([0-9a-fA-F]{2})/,
        fun(_, [Hex]) -> <<(binary_to_integer(Hex, 16))>> end, [global, {return, binary}]),
    %% Mork writes destinations as UTF-8 text, so it would link such escapes
    %% to a different address. The error carries the start of the destination.
    case unicode:characters_to_binary(Decoded, utf8, utf8) of
        Decoded -> Decoded;
        _ -> error({invalid_markdown_url, string:slice(Text, 0, 80)})
    end.

first_title([{heading, 1, _, _, Inlines} | _], Context) ->
    {Clean, _} = explicit_id(Inlines),
    #{title => string:trim(iolist_to_binary(text(Clean, Context)))};
first_title([_ | Rest], Context) -> first_title(Rest, Context);
first_title([], _) -> #{}.

text({text, Text}, Context) -> plain(Text, Context);
text({code_span, Text}, _) -> Text;
text({raw_html, _}, _) -> <<>>;
text({autolink, Uri, none}, Context) -> plain(Uri, Context);
text({autolink, _, {some, Label}}, Context) -> plain(Label, Context);
text({email_autolink, Mail}, _) -> Mail;
text({Tag, Children}, Context) when Tag =:= emphasis; Tag =:= strong;
        Tag =:= strikethrough; Tag =:= highlight -> text(Children, Context);
text({Tag, Children, _}, Context) when Tag =:= full_link; Tag =:= ref_link;
        Tag =:= full_image; Tag =:= ref_image -> text(Children, Context);
text(soft_break, _) -> <<" ">>;
text(hard_break, _) -> <<" ">>;
text(List, Context) when is_list(List) -> [text(V, Context) || V <- List];
text(_, _) -> <<>>.

%% Render distinct character references in one document so Mork builds
%% its entity table and renderer state once, even on link-heavy pages.
text_context(Source, Trusted, Options) ->
    Empty = mork@document:new(Options),
    %% Mork parses backslash pairs before rendering text. Its renderer
    %% then treats the immediate backslash before & as quoting it, even
    %% after another backslash. Do not consume pairs a second time.
    {ok, Pattern} = re:compile(~B'\\[&"<>]|&(?:#[^&;]*|[A-Za-z][A-Za-z0-9]*);'),
    Refs = case re:run(Source, Pattern, [global, {capture, first, binary}]) of
        nomatch -> [];
        {match, Matches} -> [Ref || [Ref] <- Matches]
    end,
    #{trusted => Trusted, text_document => Empty, pattern => Pattern,
        special => binary:compile_pattern([~"&", ~"\\"]),
        decoded => decoded(Refs, Empty)}.

decoded([], _) -> #{};
decoded(Refs, Empty) ->
    %% The policy pass rewrites uppercase aliases before slug generation
    %% and linkification can request the normalized spelling.
    Normal = [~"&lt;", ~"&gt;", ~"&quot;", ~"&amp;"],
    All = lists:usort(Normal ++ Refs),
    maps:from_list(lists:zip(All, render_text(All, Empty))).

plain(Text, #{text_document := Empty, pattern := Pattern, special := Special, decoded := Decoded}) ->
    case binary:match(Text, Special) of
        nomatch -> Text;
        _ ->
            re:replace(Text, Pattern, fun(Ref, _) ->
                case maps:find(Ref, Decoded) of
                    {ok, Value} -> Value;
                    %% Parsing or alias normalization created a new spelling.
                    error -> hd(render_text([Ref], Empty))
                end
            end, [global, {return, binary}])
    end.

render_text([], _) -> [];
render_text(Fragments, Empty) ->
    %% The serializer escapes text nodes, so only paragraph markup
    %% contributes a closing tag. Sentinels preserve edge whitespace.
    Blocks = [{paragraph, <<>>, [{text, <<"x", (aliases(T))/binary, "x">>}]} || T <- Fragments],
    Html = mork:to_html(Empty#document{blocks = Blocks}),
    [decode_paragraph(P) || P <- binary:split(Html, ~"x</p>\n", [global, trim])].

decode_paragraph(<<"<p>x", Escaped/binary>>) -> iolist_to_binary(unescape(Escaped)).

unescape(<<"&amp;", Rest/binary>>) -> [<<"&">> | unescape(Rest)];
unescape(<<"&lt;", Rest/binary>>) -> [<<"<">> | unescape(Rest)];
unescape(<<"&gt;", Rest/binary>>) -> [<<">">> | unescape(Rest)];
unescape(<<"&quot;", Rest/binary>>) -> [<<"\"">> | unescape(Rest)];
unescape(<<Byte, Rest/binary>>) -> [Byte | unescape(Rest)];
unescape(<<>>) -> [].

headings({heading, Level, _, Raw, Inlines}, Used, Context) ->
    {Clean, Explicit} = explicit_id(Inlines),
    {Id, Next} = case Explicit of
        undefined ->
            Base = slug(iolist_to_binary(text(Clean, Context))),
            Unique = unique_id(Base, Used, 0),
            {Unique, Used#{Unique => true}};
        _ ->
            case maps:is_key(Explicit, Used) of
                true -> error({duplicate_heading_id, Explicit});
                false -> {Explicit, Used#{Explicit => true}}
            end
    end,
    {{heading, Level, Id, Raw, Clean}, Next};
headings(Tuple, Used, Context) when is_tuple(Tuple) ->
    {Values, Next} = headings(tuple_to_list(Tuple), Used, Context),
    {list_to_tuple(Values), Next};
headings(List, Used, Context) when is_list(List) ->
    lists:mapfoldl(fun(V, Acc) -> headings(V, Acc, Context) end, Used, List);
headings(Value, Used, _) -> {Value, Used}.

explicit_id(Inlines) ->
    case lists:reverse(Inlines) of
        [{text, Tail} | Rest] ->
            case re:run(Tail, ~B/^(.*) \{#([A-Za-z][A-Za-z0-9_-]*)\}$/,
                    [unicode, dotall, {capture, [1, 2], binary}]) of
                {match, [Text, Id]} -> {lists:reverse([{text, Text} | Rest]), Id};
                nomatch -> {Inlines, undefined}
            end;
        _ -> {Inlines, undefined}
    end.

slug(Text) ->
    Lower = unicode:characters_to_nfc_binary(string:lowercase(Text)),
    Clean = re:replace(Lower, ~B/[^\p{L}\p{N}\p{M}\s_-]/, <<>>, [unicode, global, {return, binary}]),
    Slug = re:replace(string:trim(Clean), ~B/\s+/, <<"-">>, [unicode, global, {return, binary}]),
    case Slug of <<>> -> <<"section">>; _ -> Slug end.

unique_id(Base, Used, N) ->
    Id = case N of 0 -> Base; _ -> <<Base/binary, "-", (integer_to_binary(N))/binary>> end,
    case maps:is_key(Id, Used) of true -> unique_id(Base, Used, N + 1); false -> Id end.
