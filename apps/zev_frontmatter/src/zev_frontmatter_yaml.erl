%% Public yamerl document nodes preserve duplicate keys and error locations.
-module(zev_frontmatter_yaml).
-moduledoc false.
-compile(warn_missing_doc).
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
    try yamerl_constr:string(Source, [{schema, core}, {detailed_constr, true},
            {keep_duplicate_keys, true}]) of
        [] -> #{};
        [#yamerl_doc{root = #yamerl_null{}}] -> #{};
        [#yamerl_doc{root = #yamerl_map{} = Map}] -> value(Map, 0);
        _ -> error(frontmatter_expected_mapping)
    catch throw:#yamerl_exception{errors = [#yamerl_parsing_error{
            line = Line, column = Column, text = Text} | _]} ->
        %% The YAML starts on line 2 of the source document.
        error({invalid_yaml, Line + 1, Column, unicode:characters_to_binary(Text)})
    end.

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
