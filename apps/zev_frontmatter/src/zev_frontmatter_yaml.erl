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
    Tabs = tab_indented(Source),
    ok = reject(Source, Tabs),
    try yamerl_constr:string(Source, [{schema, core}, {detailed_constr, true},
            {keep_duplicate_keys, true}]) of
        [] -> #{};
        [#yamerl_doc{root = #yamerl_null{}}] -> #{};
        [#yamerl_doc{root = #yamerl_map{} = Map}] -> value(Map, 0);
        _ -> error(frontmatter_expected_mapping)
    catch throw:#yamerl_exception{errors = [#yamerl_parsing_error{
            line = Line, column = Column, text = Text} | _]} ->
        %% A syntax error on a tab-indented line names its likeliest cause.
        is_map_key(Line, Tabs) andalso unsupported(tab_indentation, Line),
        %% The YAML starts on line 2 of the source document.
        error({invalid_yaml, Line + 1, Column, unicode:characters_to_binary(Text)})
    end.

%% yamerl loads anchors, aliases, merge keys, and tab indentation as different
%% data, so its own tokens reject them before anything is constructed. It
%% emits an anchor only with a later node; the closing document supplies one.
%% Syntax errors, and parser failures past them, are left for construction.
reject(Source, Tabs) ->
    try yamerl_parser:string(<<Source/binary, "\n--- end\n">>,
            [{token_fun, reject_token(Tabs, none)}]) of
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
tab_indented(Source) ->
    Lines = binary:split(Source, [~"\r\n", ~"\n", ~"\r"], [global]),
    #{Line => Width + 1 || {Line, Text} <- lists:enumerate(Lines),
        {Width, true} <- [indent(Text, 0, false)]}.

indent(<<$\s, Rest/binary>>, Width, Tab) -> indent(Rest, Width + 1, Tab);
indent(<<$\t, Rest/binary>>, Width, _) -> indent(Rest, Width + 1, true);
indent(_, Width, Tab) -> {Width, Tab}.

%% yamerl calls this for each token in document order. A token that starts a
%% tab-indented line is structure; scalar text continued there has no token.
reject_token(Tabs, Previous) ->
    fun(Token) ->
        Name = ?TOKEN_NAME(Token),
        Line = ?TOKEN_LINE(Token),
        case Tabs of
            #{Line := First} when ?TOKEN_COLUMN(Token) =< First ->
                structural(Token) andalso unsupported(tab_indentation, Line);
            #{} -> ok
        end,
        case Token of
            #yamerl_anchor{} -> unsupported(anchor, Line);
            #yamerl_alias{} -> unsupported(alias, Line);
            #yamerl_scalar{substyle = plain, text = "<<"} when Previous =:= yamerl_mapping_key ->
                unsupported(merge_key, Line);
            _ -> ok
        end,
        {ok, reject_token(Tabs, Name)}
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
