%% A connection belongs to one serial caller. Keep the socket and stream
%% out of OTP status reports; never redirect, pipeline HTTP or retry a POST.
-module(zev_libsql_http).
-moduledoc false.
-compile(warn_missing_doc).
-export([open/1, close/1, post/3]).

-define(MAX_BODY, 10485760).
-define(MAX_LINE, 8192).

-doc false.
open(#{url := URL} = Options) ->
    try
        [] = maps:keys(Options) -- [url, token_env, busy_timeout],
        Origin = origin(URL),
        Token = maps:get(token_env, Options, none),
        _ = authorization(Token),
        Wait = maps:get(busy_timeout, Options, 500),
        true = is_integer(Wait) andalso Wait > 0 andalso Wait =< 10000,
        Db = ets:new(?MODULE, [private]),
        true = ets:insert(Db, [{origin, Origin}, {token, Token}, {busy_timeout, Wait}]),
        {ok, Db}
    catch _:_ -> {error, invalid_options}
    end;
open(_) -> {error, invalid_options}.

origin(URL) when is_binary(URL) ->
    #{host := Host, scheme := Scheme, path := Path} = URI = uri_string:parse(URL),
    [] = maps:keys(URI) -- [scheme, host, port, path],
    true = Path =:= <<>> orelse Path =:= ~"/",
    match = re:run(Host, ~B"\A[a-zA-Z0-9.-]+\z", [{capture, none}]),
    {Transport, Address, Default} = case Scheme of
        ~"https" -> {ssl, binary_to_list(Host), 443};
        ~"http" ->
            %% Resolve *.localhost ourselves, never through DNS.
            true = Host =:= ~"127.0.0.1" orelse lists:last(binary:split(Host, ~".", [global])) =:= ~"localhost",
            {gen_tcp, {127,0,0,1}, 80}
    end,
    Port = maps:get(port, URI, Default),
    true = is_integer(Port) andalso Port > 0 andalso Port =< 65535,
    {Transport, Address, Host, Port}.

authorization(none) -> [];
authorization(Name) when is_list(Name) ->
    Token = list_to_binary(os:getenv(Name)),
    match = re:run(Token, ~B"\A[A-Za-z0-9._~+/-]+=*\z", [{capture, none}]),
    ["Authorization: Bearer ", Token, "\r\n"].

-doc false.
close(Db) ->
    disconnect(Db),
    ets:delete(Db),
    ok.

disconnect(Db) ->
    case ets:take(Db, socket) of
        [{socket, {ssl, Socket}}] -> ssl:close(Socket, 0);
        [{socket, {gen_tcp, Socket}}] -> gen_tcp:close(Socket);
        [] -> ok
    end.

%% Only a timed-out reservation (no application statement sent) can be
%% classified as busy. A timeout awaiting a write or COMMIT is ambiguous.
-doc false.
post(Db, Body, Kind) ->
    try
        {M, _, Host, Port} = Origin = ets:lookup_element(Db, origin, 2),
        Bytes = json:encode(Body),
        Request = ["POST /v3/pipeline HTTP/1.1\r\nHost: ", Host, ":", integer_to_list(Port),
                   "\r\nContent-Type: application/json\r\nContent-Length: ",
                   integer_to_list(iolist_size(Bytes)), "\r\n",
                   authorization(ets:lookup_element(Db, token, 2)), "\r\n", Bytes],
        Deadline = now_ms() + 10000,
        Socket = socket(Db, Origin, Deadline),
        ok = M:send(element(2, Socket), Request),
        Until = case Kind of
            reserve -> min(Deadline, now_ms() + ets:lookup_element(Db, busy_timeout, 2));
            _ -> Deadline
        end,
        ok = packet(Socket, http_bin),
        case M:recv(element(2, Socket), 0, remaining(Until)) of
            {error, timeout} when Kind =:= reserve -> throw(busy);
            {ok, {http_response, {1,1}, 200, _}} -> ok
        end,
        Headers = headers(Socket, Deadline, #{}, 64),
        Data = body(Socket, Deadline, Headers),
        case maps:get('Connection', Headers, <<>>) of
            ~"close" -> disconnect(Db);
            _ -> ok
        end,
        Reply = json:decode(Data),
        case maps:get(~"base_url", Reply, null) of
            null -> ok;
            URL -> Origin = origin(URL)
        end,
        {ok, Reply}
    catch
        throw:busy -> disconnect(Db), {error, busy};
        _:_ -> disconnect(Db), {error, unavailable}
    end.

socket(Db, {M, Address, Host, Port}, Deadline) ->
    case ets:lookup(Db, socket) of
        [{socket, S}] -> S;
        [] ->
            Options = [binary, {active, false}, {packet_size, ?MAX_LINE},
                       {send_timeout, 5000}, {send_timeout_close, true}],
            TLS = case M of
                gen_tcp -> [];
                ssl ->
                    {ok, _} = application:ensure_all_started(ssl),
                    [{verify, verify_peer}, {server_name_indication, binary_to_list(Host)},
                     {cacerts, public_key:cacerts_get()},
                     {customize_hostname_check,
                      [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}]
            end,
            {ok, Socket} = M:connect(Address, Port, Options ++ TLS, remaining(Deadline)),
            S = {M, Socket},
            ets:insert(Db, {socket, S}),
            S
    end.

packet({gen_tcp, S}, Type) -> inet:setopts(S, [{packet, Type}]);
packet({ssl, S}, Type) -> ssl:setopts(S, [{packet, Type}]).

now_ms() -> erlang:monotonic_time(millisecond).
remaining(Deadline) -> max(0, Deadline - now_ms()).

recv({M, S}, N, Deadline) ->
    {ok, Data} = M:recv(S, N, remaining(Deadline)),
    Data.

headers(S, Deadline, Acc, Left) when Left > 0 ->
    case recv(S, 0, Deadline) of
        http_eoh -> Acc;
        {http_header, _, Name, _, Value} ->
            false = maps:is_key(Name, Acc) andalso
                    (Name =:= 'Content-Length' orelse Name =:= 'Transfer-Encoding'),
            headers(S, Deadline, Acc#{Name => string:lowercase(Value)}, Left - 1)
    end.

body(S, D, Headers) ->
    case {maps:find('Content-Length', Headers), maps:find('Transfer-Encoding', Headers)} of
        {{ok, Size}, error} ->
            match = re:run(Size, ~B"\A[0-9]{1,10}\z", [{capture, none}]),
            N = binary_to_integer(Size),
            true = N > 0 andalso N =< ?MAX_BODY,
            ok = packet(S, raw),
            recv(S, N, D);
        {error, {ok, ~"chunked"}} ->
            chunks(S, D, ?MAX_BODY, [])
    end.

chunks(S, D, Left, Acc) ->
    ok = packet(S, line),
    Line = recv(S, 0, D),
    {match, [Size]} = re:run(Line, ~B"\A([0-9a-fA-F]{1,10})\r\n\z", [{capture, [1], binary}]),
    case binary_to_integer(Size, 16) of
        0 ->
            ~"\r\n" = recv(S, 0, D),
            iolist_to_binary(lists:reverse(Acc));
        N when N =< Left ->
            ok = packet(S, raw),
            <<Data:N/binary, "\r\n">> = recv(S, N+2, D),
            chunks(S, D, Left-N, [Data | Acc])
    end.
