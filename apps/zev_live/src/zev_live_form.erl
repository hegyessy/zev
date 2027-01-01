%% Decode bounded browser events. File bytes stay binary; they are never base64
%% encoded or written to a path supplied by the browser. Cowlib is already the
%% HTTP parser used by Ze'ev's Cowboy adapter.
-module(zev_live_form).
-moduledoc false.
-compile(warn_missing_doc).
-export([decode/2]).

decode(#{request := #{headers := Headers, body := Body}}, Limits) ->
    try
        require(byte_size(Body) =< maps:get(request_bytes, Limits), 413),
        Type = maps:get(~"content-type", Headers, <<>>),
        require(Type =/= <<>>, 415),
        Input = case cow_multipart:parse_content_type(Type) of
            {~"application", ~"json", _} ->
                case decode_json(Body) of
                    #{~"fields" := Fields} = Json -> Json#{~"fields" := validate_fields(Fields, Limits)};
                    Json -> Json
                end;
            {~"multipart", ~"form-data", Params} ->
                Meta = maps:get(~"x-zev-event", Headers),
                require(byte_size(Meta) =< 2048, 400),
                #{~"op" := ~"event"} = Event = decode_json(Meta),
                require(not maps:is_key(~"fields", Event), 400),
                [Boundary] = [V || {~"boundary", V} <- Params],
                require(byte_size(Boundary) > 0 andalso byte_size(Boundary) =< 70, 400),
                Fields = parts(Body, Boundary, Limits, 0, #{}),
                Event#{~"fields" => Fields};
            _ -> throw({invalid, 415})
        end,
        require(is_map(Input), 400),
        {ok, Input}
    catch
        throw:{invalid, Status} -> {error, Status};
        _:_ -> {error, 400}
    end.

decode_json(Body) ->
    {Value, ok, Rest} = json:decode(Body, ok, #{object_finish => fun(Pairs, Acc) ->
        Map = maps:from_list(Pairs),
        require(map_size(Map) =:= length(Pairs), 400),
        {Map, Acc}
    end}),
    require(string:trim(Rest, both, " \t\n\r") =:= <<>>, 400),
    Value.

validate_fields(Fields, Limits) when is_map(Fields) ->
    Count = maps:fold(fun(Name, Value, N) ->
        name(Name),
        Values = case Value of
            B when is_binary(B) -> [B];
            L when is_list(L), L =/= [] -> L;
            _ -> throw({invalid, 400})
        end,
        [text(V, maps:get(field_bytes, Limits)) || V <- Values],
        N + length(Values)
    end, 0, Fields),
    require(Count =< maps:get(max_fields, Limits), 413),
    maps:map(fun
        (_, [Only]) -> Only;
        (_, Value) -> Value
    end, Fields);
validate_fields(_, _) -> throw({invalid, 400}).

parts(Body, Boundary, Limits, Count, Fields) ->
    %% A complete request is supplied by the HTTP adapter. A truncated boundary
    %% or header is malformed, rather than a request to read indefinitely.
    case cow_multipart:parse_headers(Body, Boundary) of
        {done, Rest} ->
            require(Rest =:= <<>> orelse Rest =:= ~"\r\n", 400),
            maps:map(fun(_, Rev) ->
                case lists:reverse(Rev) of [One] -> One; Many -> Many end
            end, Fields);
        {ok, Headers, Tail} ->
            require(Count < maps:get(max_fields, Limits), 413),
            require(byte_size(Body) - byte_size(Tail) =< 8192, 413),
            require(length(Headers) =:= map_size(maps:from_list(Headers)), 400),
            %% Browser multipart uses binary bytes, with no transfer encoding.
            require(not lists:keymember(~"content-transfer-encoding", 1, Headers), 400),
            {done, Data, Next} = cow_multipart:parse_body(Tail, Boundary),
            {Name, Value} = case cow_multipart:form_data(Headers) of
                {data, Key} ->
                    text(Data, maps:get(field_bytes, Limits)),
                    {Key, Data};
                {file, Key, Filename, ContentType} ->
                    text(Filename, 1024),
                    text(ContentType, 256),
                    require(byte_size(Data) =< maps:get(upload_bytes, Limits), 413),
                    {Key, #{filename => Filename, content_type => ContentType, data => Data}}
            end,
            name(Name),
            parts(Next, Boundary, Limits, Count + 1,
                Fields#{Name => [Value | maps:get(Name, Fields, [])]});
        _ -> throw({invalid, 400})
    end.

name(Name) ->
    text(Name, 128),
    require(byte_size(Name) > 0, 400).
text(Value, Max) ->
    require(is_binary(Value), 400),
    require(byte_size(Value) =< Max, 413),
    require(is_binary(unicode:characters_to_binary(Value)), 400).
require(true, _) -> ok;
require(false, Status) -> throw({invalid, Status}).
