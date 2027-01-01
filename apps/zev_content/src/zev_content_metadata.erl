%% Publishing rules belong to the collection, independent of its renderer.
-module(zev_content_metadata).
-moduledoc false.
-compile(warn_missing_doc).
-export([options/1, prepare/5, index_path/1]).

-doc false.
options(Options) ->
    maps:foreach(fun(Key, Value) ->
        case Key of
            layout -> layout(Value);
            layouts ->
                zev_options:require(is_map(Value), content, layouts, expected_map),
                maps:foreach(fun(Name, Target) ->
                    zev_options:require(is_binary(Name) andalso byte_size(Name) > 0,
                        content, layouts, expected_nonempty_binary_keys),
                    layout(Target)
                end, Value);
            _ -> ok
        end
    end, Options),
    case maps:find(path, Options) of
        error -> Options;
        {ok, Path} ->
            {Base, Parameter} = path(Path),
            Options#{path => Base, parameter => Parameter}
    end.

layout(false) -> ok;
layout(Name) when is_binary(Name), byte_size(Name) > 0 -> ok;
layout(Module) when is_atom(Module) ->
    _ = code:ensure_loaded(Module),
    zev_options:require(erlang:function_exported(Module, render, 1), content,
        layout, expected_layout_renderer);
layout(_) -> zev_options:require(false, content, layout, expected_atom_binary_or_false).

path(Path) when is_binary(Path) ->
    Base = string:trim(Path, trailing, "/"),
    Parts = binary:split(Base, <<"/">>, [global]),
    case {Parts, lists:last(Parts), [P || <<":", P/binary>> <- Parts]} of
        {[<<>> | _], <<":", Parameter/binary>>, [Parameter]} when Parameter =/= <<>> ->
            try zev_router:path(Base, #{Parameter => ~"entry"}) of
                _ -> {Base, Parameter}
            catch error:_ -> error({invalid_content_route, Path}) end;
        _ -> error({invalid_content_route, Path})
    end;
path(Path) -> error({invalid_content_route, Path}).

-doc false.
index_path(Path) ->
    {Position, 1} = lists:last(binary:matches(Path, <<"/">>)),
    case Position of
        0 -> <<"/">>;
        _ -> binary:part(Path, 0, Position)
    end.

-doc false.
prepare(Name, Bundle, Meta0, Options, Files) ->
    Meta = date(Name, Meta0),
    case Options of
        #{path := Path, parameter := Parameter} ->
            Url = zev_router:path(<<Path/binary, "/">>,
                #{Parameter => maps:get(slug, Meta)}),
            Presentation = case maps:find(layout, Meta) of
                error -> #{};
                {ok, Key} ->
                    case maps:find(Key, maps:get(layouts, Options, #{})) of
                        {ok, Target} -> #{layout => Target};
                        error -> error({unknown_content_layout, Name, Key})
                    end
            end,
            IndexUrl = zev_router:path(index_path(Path), #{}),
            Presentation#{metadata => styles(Name, Bundle,
                Meta#{url => Url, index_url => IndexUrl}, Files)};
        _ -> #{metadata => maps:without([url, index_url], Meta)}
    end.

styles(Name, Bundle, Meta, Files) ->
    case maps:find(styles, Meta) of
        error -> Meta;
        {ok, Styles} when is_list(Styles) ->
            Urls = [style(Name, Bundle, Style, maps:get(url, Meta), Files) || Style <- Styles],
            Meta#{styles => Urls};
        {ok, Value} -> error({invalid_content_styles, Name, Value, expected_adjacent_css_names})
    end.

style(Name, Bundle, Style, Url, Files) ->
    Valid = is_binary(Style) andalso Bundle =/= false andalso
        re:run(Style, ~B/^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*[.]css\z/,
            [caseless, {capture, none}]) =:= match,
    case Valid andalso maps:is_key(filename:join(Bundle, Style), Files) of
        true -> <<Url/binary, Style/binary>>;
        false -> error({invalid_content_style, Name, Style, expected_existing_adjacent_css})
    end.

date(Name, #{date := Value} = Meta) ->
    try published_at(Value) of
        Timestamp -> Meta#{published_at => Timestamp}
    catch error:_ -> error({invalid_content_date, Name, Value,
        expected_date_or_rfc3339_with_microsecond_precision}) end;
date(_, Meta) -> maps:remove(published_at, Meta).

published_at(Value) when is_binary(Value) ->
    case re:run(Value, ~B/^[0-9]{4}-[0-9]{2}-[0-9]{2}\z/,
            [{capture, none}]) of
        match ->
            valid_date(Value),
            calendar:rfc3339_to_system_time(<<Value/binary, "T00:00:00Z">>,
                [{unit, microsecond}]);
        nomatch ->
            match = re:run(Value,
                ~B/^[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?([Zz]|[+-][0-9]{2}:[0-9]{2})\z/,
                [{capture, none}]),
            <<Day:10/binary, _:1/binary, H:2/binary, ":", M:2/binary, ":",
                S:2/binary, _/binary>> = Value,
            valid_date(Day),
            true = binary_to_integer(H) < 24,
            true = binary_to_integer(M) < 60,
            true = binary_to_integer(S) < 60,
            offset(Value),
            calendar:rfc3339_to_system_time(Value, [{unit, microsecond}])
    end.

valid_date(<<Y:4/binary, "-", M:2/binary, "-", D:2/binary>>) ->
    true = calendar:valid_date({binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)}).

offset(Value) ->
    case binary:last(Value) of
        Z when Z =:= $Z; Z =:= $z -> ok;
        _ ->
            Size = byte_size(Value) - 6,
            <<_:Size/binary, Sign, H:2/binary, ":", M:2/binary>> = Value,
            true = binary_to_integer(H) < 24,
            true = binary_to_integer(M) < 60,
            false = Sign =:= $- andalso H =:= <<"00">> andalso M =:= <<"00">>
    end.
