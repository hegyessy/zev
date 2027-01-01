%% Public yamerl document nodes preserve duplicate keys and error locations.
-module(zev_frontmatter_yaml).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("yamerl/include/yamerl_tokens.hrl").
-include_lib("yamerl/include/yamerl_nodes.hrl").
-include_lib("yamerl/include/yamerl_errors.hrl").
-export([decode/1]).

decode(Source) ->
    {ok, _} = application:ensure_all_started(yamerl),
    %% Do not inherit application-wide constructors for Erlang atoms/functions.
    case application:get_env(yamerl, node_mods, []) of
        [] -> ok;
        _ -> error(frontmatter_yaml_extensions_not_supported)
    end,
    ok = utf8(Source),
    %% yamerl attaches an anchor only to a later node. A closing document
    %% supplies one, on a line of its own after the source.
    Closed = <<Source/binary, "\n--- end\n">>,
    Lines = binary:split(Closed, [~"\r\n", ~"\n", ~"\r"], [global]),
    Tabs = tab_indented(Lines),
    ok = reject(Closed, Tabs, length(Lines) - 1),
    try yamerl_constr:string(Source, [{schema, core}, {detailed_constr, true},
            {keep_duplicate_keys, true}]) of
        [] -> #{};
        [#yamerl_doc{root = #yamerl_null{}}] -> #{};
        [#yamerl_doc{root = #yamerl_map{} = Map}] -> value(Map, 0);
        _ -> error(frontmatter_expected_mapping)
    catch
        throw:#yamerl_exception{errors = [#yamerl_parsing_error{
                line = Line, column = Column, text = Text} | _]} ->
            %% A syntax error on a tab-indented line names its likeliest cause.
            is_map_key(Line, Tabs) andalso unsupported(tab_indentation, Line),
            %% The YAML starts on line 2 of the source document.
            error({invalid_yaml, Line + 1, Column, unicode:characters_to_binary(Text)});
        %% yamerl has no clause for a control character in a key or in plain
        %% or quoted text. Name the first one, which it may have read as
        %% part of a comment or block text before the one it stopped at.
        error:function_clause:Stack ->
            case re:run(Source, ~B/[\x00-\x08\x0b\x0c\x0e-\x1f]/) of
                {match, [{At, 1}]} -> error({invalid_frontmatter_character, line(Source, At)});
                nomatch -> erlang:raise(error, function_clause, Stack)
            end
    end.

%% yamerl reports invalid UTF-8 by byte offset, without a line.
utf8(Source) ->
    case unicode:characters_to_binary(Source, utf8, utf8) of
        Source -> ok;
        {_, Valid, _} -> error({invalid_frontmatter_utf8, line(Source, byte_size(Valid))})
    end.

%% The source line of the byte at this offset in the YAML, which starts on
%% line 2 of the source document. Lines are split as yamerl counts them.
line(Source, At) ->
    length(binary:split(binary:part(Source, 0, At), [~"\r\n", ~"\n", ~"\r"], [global])) + 1.

%% yamerl loads anchors, aliases, merge keys, and tab indentation as different
%% data, so its own tokens reject them before anything is constructed. They
%% also find the marker that starts a second document, before any error in
%% what follows it. `End` is the line of the closing document. Syntax errors,
%% and parser failures past them, are left for construction.
reject(Closed, Tabs, End) ->
    try yamerl_parser:string(Closed, [{token_fun, reject_token(Tabs, End, none)}]) of
        _ -> ok
    catch
        error:{unsupported_frontmatter_yaml, _, _} = Reason -> error(Reason);
        _:_ -> ok
    end,
    %% Construction starts with the heap it had before this check.
    true = erlang:garbage_collect(),
    ok.

%% Lines whose leading whitespace contains a tab, with the column of their
%% first other character. Lines are split as yamerl counts them.
tab_indented(Lines) ->
    #{Line => Width + 1 || {Line, Text} <- lists:enumerate(Lines),
        {Width, true} <- [indent(Text, 0, false)]}.

indent(<<$\s, Rest/binary>>, Width, Tab) -> indent(Rest, Width + 1, Tab);
indent(<<$\t, Rest/binary>>, Width, _) -> indent(Rest, Width + 1, true);
indent(_, Width, Tab) -> {Width, Tab}.

%% yamerl calls this for each token in document order. A token that starts a
%% tab-indented line is structure; scalar text continued there has no token.
reject_token(Tabs, End, Previous) ->
    fun(Token) ->
        Line = ?TOKEN_LINE(Token),
        case Tabs of
            #{Line := First} when ?TOKEN_COLUMN(Token) =< First ->
                structural(Token) andalso unsupported(tab_indentation, Line);
            #{} -> ok
        end,
        case {Previous, Token} of
            %% A `...` or `---` marker ended the document, and more follows it
            %% before the closing document.
            {#yamerl_doc_end{line = Marker}, _} when Line < End ->
                unsupported(multiple_documents, Marker);
            {_, #yamerl_anchor{}} -> unsupported(anchor, Line);
            {_, #yamerl_alias{}} -> unsupported(alias, Line);
            {#yamerl_mapping_key{}, #yamerl_scalar{substyle = plain, text = "<<"}} ->
                unsupported(merge_key, Line);
            _ -> ok
        end,
        {ok, reject_token(Tabs, End, Token)}
    end.

%% Tokens placed where the source has a character, not where parsing stood
%% or where yamerl implies an empty value.
structural(#yamerl_collection_end{style = Style}) -> Style =:= flow;
structural(#yamerl_scalar{substyle = plain, text = []}) -> false;
structural(Token) ->
    lists:member(?TOKEN_NAME(Token), [yamerl_scalar, yamerl_collection_start,
        yamerl_sequence_entry, yamerl_mapping_key, yamerl_mapping_value]).

%% The YAML starts on line 2 of the source document.
-spec unsupported(atom(), pos_integer()) -> no_return().
unsupported(Feature, Line) -> error({unsupported_frontmatter_yaml, Feature, Line + 1}).

value(_, Depth) when Depth > 16 -> error(frontmatter_depth_limit);
value(#yamerl_map{pairs = Pairs}, Depth) ->
    lists:foldl(fun
        ({#yamerl_str{text = Text, pres = Position}, V}, Acc) ->
            Key = unicode:characters_to_binary(Text),
            case maps:is_key(Key, Acc) of
                true -> error({duplicate_frontmatter_key, Key, proplists:get_value(line, Position) + 1});
                false -> Acc#{Key => value(V, Depth + 1)}
            end;
        (_, _) -> error(frontmatter_expected_text_key)
    end, #{}, Pairs);
value(#yamerl_seq{entries = Entries}, Depth) -> [value(V, Depth + 1) || V <- Entries];
value(#yamerl_str{text = Text}, _) -> unicode:characters_to_binary(Text);
value(#yamerl_bool{value = V}, _) -> V;
value(#yamerl_int{value = V}, _) -> V;
value(#yamerl_float{value = V}, _) when is_float(V) -> V;
value(#yamerl_null{}, _) -> null;
value(_, _) -> error(frontmatter_unsupported_value).
