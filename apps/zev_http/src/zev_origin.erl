%% Exact browser-origin matching; never infer a trusted origin from Host.
-module(zev_origin).
-moduledoc false.
-compile(warn_missing_doc).
-export([valid/1, canonical/1, loopback/1, matches/2]).

valid(Origin) when is_binary(Origin), byte_size(Origin) =< 2048 ->
    try uri_string:parse(Origin) of
        #{scheme := Scheme, host := Host} = Parts ->
            lists:member(Scheme, [<<"http">>, <<"https">>]) andalso
            valid_host(Host) andalso map_size(maps:without([scheme, host, port, path], Parts)) =:= 0
            andalso maps:get(path, Parts, <<>>) =:= <<>>
            andalso valid_port(maps:get(port, Parts, 443));
        _ -> false
    catch _:_ -> false
    end;
valid(_) -> false.

valid_host(Host) ->
    byte_size(Host) > 0 andalso byte_size(Host) =< 253 andalso
    (re:run(Host, ~B/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/, [{capture, none}]) =:= match
     orelse case inet:parse_ipv6_address(binary_to_list(Host)) of {ok, _} -> true; _ -> false end).
valid_port(Port) -> is_integer(Port) andalso Port > 0 andalso Port =< 65535.

%% The one spelling a browser sends for a valid origin: the port as a plain
%% number, and no port at all when it is the scheme's default. Every configured
%% origin passes through here once, so `matches/2` and the allowlists can keep
%% comparing request bytes exactly. Request headers are never rewritten.
canonical(Origin) ->
    Parts = uri_string:parse(Origin),
    Default = case Parts of #{scheme := <<"https">>} -> 443; _ -> 80 end,
    uri_string:recompose(case Parts of
        #{port := Default} -> maps:remove(port, Parts);
        _ -> Parts
    end).

loopback(Origin) ->
    valid(Origin) andalso case uri_string:parse(Origin) of
        #{scheme := <<"http">>, host := Host} ->
            lists:member(Host, [<<"localhost">>, <<"127.0.0.1">>, <<"::1">>]);
        _ -> false
    end.

matches(Headers, Allowed) ->
    case maps:find(<<"origin">>, Headers) of
        {ok, Origin} -> valid(Origin) andalso lists:member(Origin, Allowed);
        error -> referer(maps:get(<<"referer">>, Headers, <<>>), Allowed)
    end.

referer(Referer, Allowed) when is_binary(Referer), byte_size(Referer) =< 8192 ->
    try uri_string:parse(Referer) of
        #{scheme := _, host := _} = Parts ->
            not maps:is_key(userinfo, Parts) andalso not maps:is_key(fragment, Parts) andalso
            case uri_string:recompose((maps:with([scheme, host, port], Parts))#{path => <<>>}) of
                Origin when is_binary(Origin) -> valid(Origin) andalso lists:member(Origin, Allowed);
                _ -> false
            end;
        _ -> false
    catch _:_ -> false
    end;
referer(_, _) -> false.
