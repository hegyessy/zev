%% No sockets, processes, dependencies, or dynamically created atoms.
-module(zev_router).
-moduledoc """
Compiles/matches HTTP routes without processes or sockets.

Declarations pair uppercase binary methods and decoded binary paths with arbitrary
targets. Whole `:id` segments capture binaries. Literal paths beat parameter paths
before method selection. Explicit HEAD wins; otherwise HEAD falls back to GET.

`match/3` decodes percent escapes once from paths without query/fragment.
`path/2` and `path/3` encode decoded values by segment. Parameters/incoming paths
never create atoms.
""".
-compile(warn_missing_doc).
-export([compile/1, match/3, routes/1, path/2, path/3, prefix/2, format_error/2]).
-export_type([router/0, route/0]).

-doc "Compiled routing table returned by `compile/1`; its representation is private.".
-opaque router() :: map().
-doc "An uppercase method, decoded path declaration, and caller-defined target value.".
-type route() :: {binary(), binary(), term()}.

-doc """
Compiles declarations, storing targets uninterpreted.

Methods contain uppercase ASCII letters only. Paths start with `/`, using literal
segments or whole `:name` parameters. Literals cannot contain a space, `?`,
`#` or `%`. Supply such values through parameters in `path/2` or `path/3`. Parameter names
are unique per route: letters/digits/underscores, starting with letter/underscore.

Pass a proper list or get `invalid_routes`. Each entry must be a
three-element tuple with a binary method. Other shapes raise
`{invalid_route, Route}`. Invalid field values raise `invalid_method`, `invalid_route_path`, or
`invalid_parameter` errors with the offending value. Duplicate method/path shapes
raise `{duplicate_route, Method}`, even with different parameter names.
The exception metadata identifies the second path declaration.
""".
-spec compile([route()]) -> router().
compile(Routes) ->
    compile_routes(Routes, #{}).

compile_routes([], Router) -> Router;
compile_routes([Route | Rest], Router) ->
    compile_routes(Rest, compile_route(Route, Router));
compile_routes(_, _) -> error(invalid_routes).

-doc false.
format_error({duplicate_route, Method}, [{_, _, _, Info} | _]) ->
    #{cause := #{path := Path}} = proplists:get_value(error_info, Info),
    #{general => io_lib:format("Duplicate ~ts route at ~tp", [Method, Path])}.

%% Construct from decoded values, encoding each segment exactly once. This
%% validates construction, not method/target selection among overlapping routes.
-doc """
Builds an encoded local path; equivalent to `path(<<>>, Pattern, Params)`.
For example, `path(~"/people/:name", #{~"name" => ~"Ada Lovelace"})` returns
`~"/people/Ada%20Lovelace"`.
""".
-spec path(binary(), #{binary() => binary()}) -> binary().
path(Pattern, Params) -> path(<<>>, Pattern, Params).

-doc """
Builds an encoded local path under a literal `prefix/2` prefix.
`Params` must have exactly the declaration's binary keys. Values are nonempty
decoded binaries, excluding slashes, backslashes, controls, `.`/`..`. Percent
signs encode as data; pass originals, not encoded segments.

Missing/extra keys raise `{invalid_path_parameters, Detail}`; invalid values raise
`{invalid_path_parameter, Name, invalid_segment}`. Results over 8192 bytes or
starting `//` raise `{invalid_generated_path, Detail}`. Does not check route/method
matching.
""".
-spec path(binary(), binary(), #{binary() => binary()}) -> binary().
path(Prefix, Pattern, Params) ->
    case is_map(Params) of
        true -> ok;
        false -> error({invalid_path_parameters, expected_map})
    end,
    {_, Parts, Names} = prefixed_parts(Prefix, Pattern),
    parameter_keys(Names, Params),
    Path = iolist_to_binary([<<"/">>, lists:join(<<"/">>, encode_parts(Parts, Names, Params))]),
    case Path of
        <<"//", _/binary>> -> error({invalid_generated_path, network_path});
        _ when byte_size(Path) > 8192 -> error({invalid_generated_path, too_long});
        %% The declaration fixes segment boundaries and their count. Validated
        %% values cannot add separators; encoding preserves their decoded bytes.
        _ -> Path
    end.

%% A literal prefix for route registration. Empty and '/' mean the site root;
%% other prefixes have no trailing slash. Patterns remain unencoded declarations.
-doc """
Adds a literal prefix to an unencoded declaration, preserving its parameters.
Empty prefix or `/` means root; others must be absolute literal paths without
trailing slash, parameters, or leading `//`. Pattern must start with `/`.
Invalid prefixes raise `{invalid_path_prefix, Detail}`; pattern errors follow
`compile/1`. Use for route registration; `path/3` builds URLs.
""".
-spec prefix(binary(), binary()) -> binary().
prefix(Prefix, Pattern) ->
    {Declaration, _, _} = prefixed_parts(Prefix, Pattern),
    Declaration.

prefixed_parts(Prefix, Pattern) ->
    Base = literal_prefix(Prefix),
    case Pattern of
        <<"/", _/binary>> -> ok;
        _ -> error({invalid_route_path, Pattern})
    end,
    Declaration = <<Base/binary, Pattern/binary>>,
    {Parts, Names} = route_parts(Declaration),
    {Declaration, Parts, Names}.

literal_prefix(<<>>) -> <<>>;
literal_prefix(<<"/">>) -> <<>>;
literal_prefix(<<"//", _/binary>>) -> error({invalid_path_prefix, network_path});
literal_prefix(Prefix) when is_binary(Prefix) ->
    case binary:last(Prefix) of
        $/ -> error({invalid_path_prefix, trailing_slash});
        _ -> ok
    end,
    try route_parts(Prefix) of
        {_, []} -> Prefix;
        _ -> error({invalid_path_prefix, expected_literal_path})
    catch
        error:{invalid_route_path, _} -> error({invalid_path_prefix, expected_literal_path});
        error:{invalid_parameter, _} -> error({invalid_path_prefix, expected_literal_path})
    end;
literal_prefix(_) -> error({invalid_path_prefix, expected_binary}).

parameter_keys(Names, Params) ->
    Keys = lists:sort(maps:keys(Params)),
    case lists:sort(Names) -- Keys of
        [] -> ok;
        Missing -> error({invalid_path_parameters, {missing, Missing}})
    end,
    case Keys -- Names of
        [] -> ok;
        Unexpected -> error({invalid_path_parameters, {unexpected, Unexpected}})
    end.

encode_parts([], [], _) -> [];
encode_parts([param | Rest], [Name | Names], Params) ->
    [encode_parameter(Name, maps:get(Name, Params)) | encode_parts(Rest, Names, Params)];
encode_parts([{static, Segment} | Rest], Names, Params) ->
    [encode_segment(Segment) | encode_parts(Rest, Names, Params)].

encode_parameter(_, Value) when is_binary(Value), byte_size(Value) > 8192 ->
    error({invalid_generated_path, too_long});
encode_parameter(Name, Value) ->
    case is_binary(Value) andalso Value =/= <<>> andalso Value =/= <<".">> andalso Value =/= <<"..">>
        andalso lists:all(fun(C) -> C >= 32 andalso C =/= 127 andalso C =/= $/ andalso C =/= $\\ end,
            binary_to_list(Value)) of
        true -> encode_segment(Value);
        false -> error({invalid_path_parameter, Name, invalid_segment})
    end.

%% Only RFC 3986 unreserved bytes stay literal; this is not form encoding.
encode_segment(Segment) ->
    [case unreserved(C) of
        true -> C;
        false -> [$%, hex_digit(C bsr 4), hex_digit(C band 15)]
    end || C <- binary_to_list(Segment)].

unreserved(C) -> (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z)
    orelse (C >= $0 andalso C =< $9) orelse lists:member(C, "-._~").
hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $A + N - 10.

%% Explicit declarations only; HEAD fallback is a matching rule. Sorting by
%% path and method makes tooling independent of map or declaration order.
-doc """
Returns explicit declarations sorted by path, then method, preserving targets and
parameter names. HEAD-to-GET fallback adds no inventory entry.
""".
-spec routes(router()) -> [route()].
routes(Router) ->
    lists:sort(fun({M1, P1, _}, {M2, P2, _}) ->
        {P1, M1} =< {P2, M2}
    end, collect_routes(Router, [], [])).

collect_routes(Node, Parts, Acc) ->
    maps:fold(fun
        (routes, Leaf, Found) ->
            maps:fold(fun(Method, {Target, Names}, Entries) ->
                Segments = declared_segments(lists:reverse(Parts), Names),
                Path = iolist_to_binary([<<"/">>, lists:join(<<"/">>, Segments)]),
                [{Method, Path, Target} | Entries]
            end, Found, Leaf);
        (Part, Child, Found) -> collect_routes(Child, [Part | Parts], Found)
    end, Acc, Node).

declared_segments([], []) -> [];
declared_segments([param | Rest], [Name | Names]) ->
    [<<":", Name/binary>> | declared_segments(Rest, Names)];
declared_segments([{static, Segment} | Rest], Names) ->
    [Segment | declared_segments(Rest, Names)].

-doc """
Matches an uppercase binary method and incoming path. Returns:
`{ok, Target, Params}` with decoded binary keys/values, `not_found`,
`{method_not_allowed, AllowedMethods}`, or `{error, bad_path}`. Allowed methods
are sorted, adding HEAD when GET exists. Literal paths win before methods;
method mismatch never retries a parameter route. A method that is not a binary
is a method no route declares, as a path that is not a binary is a bad path.

Paths must start with `/`, contain valid percent escapes, and stay within 8192
bytes/128 segments. Rejects dot segments, decoded separators, and controls.
Pass no `?query`/`#fragment`. Trailing slashes matter; parameters reject empty segments.
""".
-spec match(router(), binary(), binary()) ->
    {ok, term(), #{binary() => binary()}} |
    {method_not_allowed, [binary()]} | not_found | {error, bad_path}.
%% No guard on the method: a failed head would raise function_clause with the
%% compiled router, handler closures included, in the frame.
match(Router, Method, Path) ->
    case path_segments(Path) of
        {ok, Segments} ->
            case lookup(Router, Segments, []) of
                not_found -> not_found;
                {Leaf, Values} -> select_method(Leaf, Method, Values)
            end;
        error -> {error, bad_path}
    end.

compile_route({Method, Path, Target}, Router) when is_binary(Method) ->
    case valid_method(Method) of
        false -> error({invalid_method, Method});
        true -> ok
    end,
    {Parts, Names} = route_parts(Path),
    insert(Router, Parts, Method, {Target, Names}, Path);
compile_route(Route, _) -> error({invalid_route, Route}).

%% Shared declaration validation for matching and path construction.
route_parts(Path) ->
    %% Route declarations use literal segments and :name parameters.
    %% Percent escapes belong only to incoming paths, never declarations.
    case is_binary(Path) andalso binary:match(Path, <<"%">>) =:= nomatch of
        true -> ok;
        false -> error({invalid_route_path, Path})
    end,
    case path_segments(Path) of
        {ok, Segments} ->
            pattern(Segments, [], []);
        error -> error({invalid_route_path, Path})
    end.

valid_method(<<>>) -> false;
valid_method(Method) ->
    lists:all(fun(C) -> C >= $A andalso C =< $Z end, binary_to_list(Method)).

pattern([], Parts, Names) -> {lists:reverse(Parts), lists:reverse(Names)};
pattern([<<":", Name/binary>> | Rest], Parts, Names) ->
    case valid_name(Name) andalso not lists:member(Name, Names) of
        true -> pattern(Rest, [param | Parts], [Name | Names]);
        false -> error({invalid_parameter, Name})
    end;
pattern([Segment | Rest], Parts, Names) ->
    pattern(Rest, [{static, Segment} | Parts], Names).

valid_name(<<First, Rest/binary>>) when
    (First >= $a andalso First =< $z) orelse
    (First >= $A andalso First =< $Z) orelse First =:= $_ ->
    lists:all(fun(C) ->
        (C >= $a andalso C =< $z) orelse
        (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9) orelse C =:= $_
    end, binary_to_list(Rest));
valid_name(_) -> false.

insert(Node, [], Method, Entry, Path) ->
    Leaf = maps:get(routes, Node, #{}),
    case maps:is_key(Method, Leaf) of
        true -> error({duplicate_route, Method}, none,
            [{error_info, #{module => ?MODULE, cause => #{path => Path}}}]);
        false -> Node#{routes => Leaf#{Method => Entry}}
    end;
insert(Node, [Part | Rest], Method, Entry, Path) ->
    Child = insert(maps:get(Part, Node, #{}), Rest, Method, Entry, Path),
    Node#{Part => Child}.

lookup(Node, [], Values) ->
    case maps:find(routes, Node) of
        {ok, Leaf} -> {Leaf, lists:reverse(Values)};
        error -> not_found
    end;
lookup(Node, [Segment | Rest], Values) ->
    Static = case maps:find({static, Segment}, Node) of
        {ok, Child} -> lookup(Child, Rest, Values);
        error -> not_found
    end,
    case Static of
        not_found when Segment =/= <<>> ->
            case maps:find(param, Node) of
                {ok, ParamChild} -> lookup(ParamChild, Rest, [Segment | Values]);
                error -> not_found
            end;
        _ -> Static
    end.

select_method(Leaf, Method, Values) ->
    Entry = case maps:find(Method, Leaf) of
        error when Method =:= <<"HEAD">> -> maps:find(<<"GET">>, Leaf);
        Result -> Result
    end,
    case Entry of
        {ok, {Target, Names}} -> {ok, Target, maps:from_list(lists:zip(Names, Values))};
        error ->
            Methods = maps:keys(Leaf),
            Allowed = case maps:is_key(<<"GET">>, Leaf) of
                true -> [<<"HEAD">> | Methods];
                false -> Methods
            end,
            {method_not_allowed, lists:usort(Allowed)}
    end.

path_segments(Path) when is_binary(Path), byte_size(Path) =< 8192 ->
    case Path of
        <<"/", Rest/binary>> ->
            Raw = binary:split(Rest, <<"/">>, [global]),
            case length(Raw) =< 128 of
                true -> decode_segments(Raw, []);
                false -> error
            end;
        _ -> error
    end;
path_segments(_) -> error.

decode_segments([], Acc) -> {ok, lists:reverse(Acc)};
decode_segments([Raw | Rest], Acc) ->
    case decode(Raw, []) of
        {ok, Segment} when Segment =/= <<".">>, Segment =/= <<"..">> ->
            decode_segments(Rest, [Segment | Acc]);
        _ -> error
    end.

decode(<<>>, Acc) -> {ok, list_to_binary(lists:reverse(Acc))};
decode(<<"%", A, B, Rest/binary>>, Acc) ->
    case {hex(A), hex(B)} of
        {error, _} -> error;
        {_, error} -> error;
        {Hi, Lo} -> decoded_byte(Hi * 16 + Lo, Rest, Acc)
    end;
decode(<<"%", _/binary>>, _) -> error;
decode(<<C, Rest/binary>>, Acc) when C =/= $?, C =/= $#, C =/= $\s ->
    decoded_byte(C, Rest, Acc);
decode(_, _) -> error.

decoded_byte(C, Rest, Acc) when C >= 32, C =/= 127, C =/= $/, C =/= $\\ ->
    decode(Rest, [C | Acc]);
decoded_byte(_, _, _) -> error.

hex(C) when C >= $0, C =< $9 -> C - $0;
hex(C) when C >= $a, C =< $f -> C - $a + 10;
hex(C) when C >= $A, C =< $F -> C - $A + 10;
hex(_) -> error.
