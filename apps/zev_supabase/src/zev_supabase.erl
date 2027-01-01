-module(zev_supabase).
-moduledoc "Stateless HTTPS JSON requests with explicit credentials; no cached tokens.".
-compile(warn_missing_doc).
-export([new/1, key_type/1, request/6]).
-export_type([client/0]).
-doc "Opaque reusable HTTPS origin, credential and request limits.".
-opaque client() :: map().

-doc """
Builds a reusable client without making a request.

Required: `url`, a binary HTTPS origin without credentials, query, fragment or
non-root path. IP literals require a certificate with the matching IP address. Bracket IPv6 literals.
Pass `key`, a nonempty `sb_publishable_` or `sb_secret_` key. Legacy JWT
keys are rejected. Positive integer options: `timeout` (5000 ms per complete
request), `max_body` (1048576 bytes).

TLS verifies hostname and system certificate authorities. Replace that trust
source with either `cacerts` (nonempty list of DER binaries) or `cacertfile`
(existing PEM path). Invalid/unknown configuration raises
`{invalid_option, supabase, Key, Reason}`. `Key` identifies the setting;
`Reason` describes its requirement without including the supplied value. Unknown
keys report `options, unknown_keys` without printing the keys. The credential
closure prevents ordinary term printing; the client remains a trusted server value.
""".
-spec new(map()) -> client().
new(Config) when is_map(Config) ->
    Allowed = [url, key, timeout, max_body, cacerts, cacertfile],
    require(map_size(maps:without(Allowed, Config)) =:= 0, options, unknown_keys),
    URL = required(Config, url),
    URI = origin(URL),
    Key = required(Config, key),
    require(valid_key(Key), key, expected_supabase_key),
    Timeout = maps:get(timeout, Config, 5000),
    MaxBody = maps:get(max_body, Config, 1048576),
    require(is_integer(Timeout) andalso Timeout > 0, timeout, expected_positive_integer),
    require(is_integer(MaxBody) andalso MaxBody > 0, max_body, expected_positive_integer),
    Trust = trust(Config),
    %% Ordinary term formatting should not print the configured credential.
    #{host => maps:get(host, URI), port => maps:get(port, URI, 443),
      key => fun() -> Key end, timeout => Timeout, max_body => MaxBody, trust => Trust};
new(_) -> invalid(options, expected_map).

required(Config, Key) ->
    case maps:find(Key, Config) of
        {ok, Value} -> Value;
        error -> invalid(Key, required)
    end.
require(true, _, _) -> ok;
require(false, Key, Reason) -> invalid(Key, Reason).
invalid(Key, Reason) -> error({invalid_option, supabase, Key, Reason}, []).

origin(URL) ->
    require(is_binary(URL) andalso printable(URL), url, expected_https_origin),
    %% URI parsing is a trust boundary: parser exceptions can contain the URL.
    Parsed = try uri_string:parse(URL) catch _:_ -> invalid_uri end,
    case Parsed of
        #{scheme := ~"https", host := Host} = URI when is_binary(Host), byte_size(Host) > 0 ->
            Port = maps:get(port, URI, 443),
            Valid = not maps:is_key(userinfo, URI) andalso not maps:is_key(query, URI)
                andalso not maps:is_key(fragment, URI)
                andalso lists:member(maps:get(path, URI, <<>>), [<<>>, ~"/"])
                andalso is_integer(Port) andalso Port > 0 andalso Port < 65536,
            require(Valid, url, expected_https_origin),
            URI;
        _ -> invalid(url, expected_https_origin)
    end.

%% Inspect the kind of configured credential without returning its value.
-doc "Returns `publishable` or `secret` without returning the configured key; invalid clients raise `{invalid_supabase_config, configuration}`.".
-spec key_type(client()) -> publishable | secret.
key_type(Client) ->
    try
        case (maps:get(key, Client))() of
            <<"sb_publishable_", _/binary>> -> publishable;
            <<"sb_secret_", _/binary>> -> secret
        end
    catch _:_ -> error({invalid_supabase_config, configuration}, []) end.

trust(#{cacerts := Certs} = Config) ->
    require(not maps:is_key(cacertfile, Config), cacerts, {conflicts_with, cacertfile}),
    require(Certs =/= [] andalso binary_list(Certs),
        cacerts, expected_nonempty_binary_list),
    [{cacerts, Certs}];
trust(#{cacertfile := File}) ->
    %% Filesystem path conversion can raise exceptions containing the input.
    Exists = case is_list(File) orelse is_binary(File) of
        true -> try filelib:is_regular(File) catch _:_ -> false end;
        false -> false
    end,
    require(Exists, cacertfile, expected_existing_pem_path),
    [{cacertfile, File}];
trust(_) -> system.

binary_list([]) -> true;
binary_list([Bin | Rest]) when is_binary(Bin) -> binary_list(Rest);
binary_list(_) -> false.

valid_key(<<"sb_publishable_", Rest/binary>>) -> printable(Rest);
valid_key(<<"sb_secret_", Rest/binary>>) -> printable(Rest);
valid_key(_) -> false.

printable(Bin) when is_binary(Bin), byte_size(Bin) > 0 ->
    lists:all(fun(C) -> C > 32 andalso C < 127 end, binary_to_list(Bin));
printable(_) -> false.

-doc """
Sends one HTTPS JSON request with explicit `Auth`.

`Path`: binary under `/auth/v1/` or `/rest/v1/`, using ASCII letters, digits,
underscores, slashes and hyphens. `Query`: list of binary key/value pairs,
percent-encoded by this function.
`Body`: `undefined` for no payload, otherwise an OTP `json:encode/1` value.

Publishable clients accept `anonymous` or `{user, AccessToken}`; only the latter
adds a bearer header. Secret clients accept `server`. Every request sends
`apikey`; keep secrets on the server. REST POST/PATCH/DELETE request row
representations.

Returns `{ok, Status, DecodedJSON}`; empty bodies and status 204 yield `null`.
HTTP errors (400..599) return `{ok, Status, null}`, discarding provider error
bodies. Errors: `unavailable` for redirects, connection failures or timeouts,
`invalid_request` for invalid arguments, `invalid_response` for malformed framing/JSON,
`response_too_large` for oversized bodies. Each is wrapped in `{error, Reason}`.
Each call independently opens/closes TLS; no retries, redirects, pooling or
shared token state.
""".
-spec request(client(), get | post | patch | put | delete, binary(),
    [{binary(), binary()}], anonymous | server | {user, binary()}, term()) ->
    {ok, integer(), term()} | {error, unavailable | invalid_request | invalid_response | response_too_large}.
request(Client, Method, Path, Query, Auth, Body) ->
    %% Never return TLS, socket, JSON or provider diagnostics containing credentials.
    try
        Deadline = erlang:monotonic_time(millisecond) + maps:get(timeout, Client),
        Key = (maps:get(key, Client))(),
        Wire = try wire(Client, Key, Method, Path, Query, Auth, Body)
               catch _:_ -> throw(invalid_request) end,
        {ok, _} = application:ensure_all_started(ssl),
        Host = binary_to_list(maps:get(host, Client)),
        Trust = case maps:get(trust, Client) of
            system -> [{cacerts, public_key:cacerts_get()}];
            TrustOptions -> TrustOptions
        end,
        {Address, Transport} = case inet:parse_strict_address(Host) of
            {ok, IP} when tuple_size(IP) =:= 4 -> {IP, [inet]};
            {ok, IP} -> {IP, [inet6]};
            _ -> {Host, [{server_name_indication, Host}]}
        end,
        Options = Transport ++ [binary, {active, false}, {verify, verify_peer},
            {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]},
            {send_timeout, remaining(Deadline)}, {send_timeout_close, true} | Trust],
        case ssl:connect(Address, maps:get(port, Client), Options, remaining(Deadline)) of
            {ok, Socket} ->
                try
                    ok = ssl:setopts(Socket, [{send_timeout, remaining(Deadline)}]),
                    ok = ssl:send(Socket, Wire),
                    response(Socket, Deadline, maps:get(max_body, Client))
                after ssl:close(Socket, 0) end;
            {error, _} -> {error, unavailable}
        end
    catch
        throw:invalid_request -> {error, invalid_request};
        throw:response_too_large -> {error, response_too_large};
        throw:invalid_response -> {error, invalid_response};
        _:_ -> {error, unavailable}
    end.

wire(Client, Key, Method, Path, Query, Auth, Body) ->
    Verb = case Method of get -> ~"GET"; post -> ~"POST"; patch -> ~"PATCH";
        put -> ~"PUT"; delete -> ~"DELETE" end,
    true = is_binary(Path),
    true = printable(Path),
    {match, _} = re:run(Path, ~S"^/(auth|rest)/v1/[A-Za-z0-9_/-]+$"),
    Target = case Query of [] -> Path; _ -> [Path, $?, query(Query)] end,
    Authorization = case Auth of
        anonymous -> true = public_key_type(Key), [];
        server -> false = public_key_type(Key), [];
        {user, Token} ->
            true = public_key_type(Key),
            true = printable(Token),
            [~"Authorization: Bearer ", Token, ~"\r\n"]
    end,
    Host = maps:get(host, Client),
    HostHeader = case binary:match(Host, ~":") of
        nomatch -> Host;
        _ -> [~"[", Host, ~"]"]
    end,
    Port = maps:get(port, Client),
    Authority = case Port of 443 -> HostHeader; _ -> [HostHeader, $:, integer_to_binary(Port)] end,
    Payload = case Body of undefined -> <<>>; _ -> iolist_to_binary(json:encode(Body)) end,
    Prefer = case {Path, Method} of
        {<<"/rest/v1/", _/binary>>, M} when M =:= post; M =:= patch; M =:= delete ->
            ~"Prefer: return=representation\r\n";
        _ -> <<>>
    end,
    [Verb, $ , Target, ~" HTTP/1.1\r\nHost: ", Authority,
     ~"\r\nConnection: close\r\nAccept: application/json\r\nAccept-Encoding: identity\r\napikey: ", Key,
     ~"\r\n", Authorization, Prefer, ~"Content-Type: application/json\r\nContent-Length: ",
     integer_to_binary(byte_size(Payload)), ~"\r\n\r\n", Payload].

public_key_type(<<"sb_publishable_", _/binary>>) -> true;
public_key_type(<<"sb_secret_", _/binary>>) -> false.

query(Pairs) ->
    true = lists:all(fun
        ({K, V}) when is_binary(K), is_binary(V) -> true;
        (_) -> false
    end, Pairs),
    lists:join($&, [[quote(K), $=, quote(V)] || {K, V} <- Pairs]).
quote(Value) when is_binary(Value) -> uri_string:quote(Value).

remaining(Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        N when N > 0 -> N;
        _ -> throw(unavailable)
    end.

response(Socket, Deadline, Max) ->
    {Head, Buffer} = until(Socket, Deadline, <<>>, ~"\r\n\r\n", 65536),
    [StatusLine | Lines] = binary:split(Head, ~"\r\n", [global]),
    Status = status(StatusLine),
    Headers = headers(Lines),
    case Status of
        N when N >= 300, N < 400 -> {error, unavailable};
        N when N < 200 -> throw(invalid_response);
        204 -> {ok, 204, null};
        _ ->
            Bytes = body(Socket, Deadline, Headers, Buffer, Max),
            _ = remaining(Deadline),
            case {Status >= 400, Bytes} of
                {true, _} -> {ok, Status, null};
                {false, <<>>} -> {ok, Status, null};
                {false, _} ->
                    Decoded = try json:decode(Bytes)
                              catch _:_ -> throw(invalid_response) end,
                    _ = remaining(Deadline),
                    {ok, Status, Decoded}
            end
    end.

status(Line) ->
    validate_line(Line),
    case binary:split(Line, ~" ", [global]) of
        [Version, Digits | _] when Version =:= ~"HTTP/1.1"; Version =:= ~"HTTP/1.0" ->
            N = integer(Digits),
            case byte_size(Digits) =:= 3 andalso N >= 100 andalso N < 600 of
                true -> N;
                false -> throw(invalid_response)
            end;
        _ -> throw(invalid_response)
    end.

validate_line(Line) ->
    case re:run(Line, ~B/[\x00-\x08\x0a-\x1f\x7f]/, [{capture, none}]) =:= nomatch
        andalso unicode:characters_to_binary(Line) =:= Line of
        true -> ok;
        false -> throw(invalid_response)
    end.

headers(Lines) ->
    lists:foldl(fun(Line, Acc) ->
        case binary:split(Line, ~":") of
            [Name, Value] when Name =/= <<>> ->
                case re:run(Name, ~B/^[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/, [{capture, none}]) of
                    match -> ok;
                    nomatch -> throw(invalid_response)
                end,
                validate_line(Value),
                Lower = string:lowercase(Name),
                case maps:is_key(Lower, Acc) of
                    true when Lower =:= ~"content-length"; Lower =:= ~"transfer-encoding" ->
                        throw(invalid_response);
                    _ -> Acc#{Lower => string:trim(Value, both, " \t")}
                end;
            _ -> throw(invalid_response)
        end
    end, #{}, Lines).

body(Socket, Deadline, Headers, Buffer, Max) ->
    case {maps:get(~"transfer-encoding", Headers, undefined),
          maps:get(~"content-length", Headers, undefined)} of
        {undefined, undefined} -> closed_body(Socket, Deadline, Buffer, Max);
        {undefined, Length} ->
            N = integer(Length),
            cap(N, Max),
            {Data, _} = take(Socket, Deadline, Buffer, N), Data;
        {Encoding, undefined} ->
            case string:lowercase(Encoding) of
                ~"chunked" -> chunks(Socket, Deadline, Buffer, Max, []);
                _ -> throw(invalid_response)
            end;
        _ -> throw(invalid_response)
    end.

chunks(Socket, Deadline, Buffer, Max, Acc) ->
    {Line, Rest} = until(Socket, Deadline, Buffer, ~"\r\n", 1024),
    [Size | _] = binary:split(Line, ~";"),
    N = case re:run(Size, ~B/^[0-9a-fA-F]+\z/, [{capture, none}]) of
        match -> binary_to_integer(Size, 16);
        nomatch -> throw(invalid_response)
    end,
    cap(N, Max),
    case N of
        0 ->
            trailers(Socket, Deadline, Rest, 65536),
            iolist_to_binary(lists:reverse(Acc));
        _ ->
            {Data, Tail} = take(Socket, Deadline, Rest, N),
            {End, Next} = take(Socket, Deadline, Tail, 2),
            case End of ~"\r\n" -> ok; _ -> throw(invalid_response) end,
            chunks(Socket, Deadline, Next, Max - N, [Data | Acc])
    end.

trailers(Socket, Deadline, Buffer, Max) ->
    {Line, Rest} = until(Socket, Deadline, Buffer, ~"\r\n", Max),
    case Line of
        <<>> -> ok;
        _ ->
            _ = headers([Line]),
            trailers(Socket, Deadline, Rest, Max - byte_size(Line) - 2)
    end.

closed_body(Socket, Deadline, Buffer, Max) ->
    cap(byte_size(Buffer), Max),
    case ssl:recv(Socket, 0, remaining(Deadline)) of
        {ok, Next} -> closed_body(Socket, Deadline, <<Buffer/binary, Next/binary>>, Max);
        {error, closed} -> Buffer;
        {error, _} -> throw(unavailable)
    end.

take(_Socket, _Deadline, Buffer, N) when byte_size(Buffer) >= N ->
    <<Data:N/binary, Rest/binary>> = Buffer, {Data, Rest};
take(Socket, Deadline, Buffer, N) ->
    Next = recv(Socket, Deadline),
    take(Socket, Deadline, <<Buffer/binary, Next/binary>>, N).

until(Socket, Deadline, Buffer, Separator, Max) ->
    _ = remaining(Deadline),
    case binary:match(Buffer, Separator) of
        {N, Size} when N =< Max ->
            <<Data:N/binary, _:Size/binary, Rest/binary>> = Buffer, {Data, Rest};
        _ when byte_size(Buffer) > Max -> throw(invalid_response);
        nomatch ->
            Next = recv(Socket, Deadline),
            until(Socket, Deadline, <<Buffer/binary, Next/binary>>, Separator, Max)
    end.

recv(Socket, Deadline) ->
    case ssl:recv(Socket, 0, remaining(Deadline)) of
        {ok, Data} -> Data;
        {error, closed} -> throw(invalid_response);
        {error, _} -> throw(unavailable)
    end.

integer(Bin) ->
    case re:run(Bin, ~B/^[0-9]+\z/, [{capture, none}]) of
        match -> binary_to_integer(Bin);
        _ -> throw(invalid_response)
    end.
cap(N, Max) when N > Max -> throw(response_too_large);
cap(N, _) when N < 0 -> throw(invalid_response);
cap(_, _) -> ok.
