%% One connection per request. Nothing is pooled, retried or redirected, so a
%% write reaches Firestore at most once.
-module(zev_firestore_http).
-moduledoc false.
-compile(warn_missing_doc).
-export([request/5]).

-define(HOST, "firestore.googleapis.com").

-doc false.
-spec request(map(), binary(), iodata(), binary(), binary()) ->
    {ok, 200..599, binary()} | {error, unavailable | invalid_response | response_too_large}.
request(Client, Verb, Target, Token, Payload) ->
    %% Socket, TLS and parser diagnostics can contain the token or the document.
    try
        #{endpoint := Endpoint, timeout := Timeout, max_response := Max} = Client,
        Deadline = erlang:monotonic_time(millisecond) + Timeout,
        Wire = [Verb, $\s, Target, ~" HTTP/1.1\r\nHost: ", authority(Endpoint),
            ~"\r\nConnection: close\r\nAccept: application/json\r\nAccept-Encoding: identity",
            ~"\r\nAuthorization: Bearer ", Token,
            ~"\r\nContent-Type: application/json\r\nContent-Length: ",
            integer_to_binary(byte_size(Payload)), ~"\r\n\r\n", Payload],
        {ok, Socket} = connect(Endpoint, Deadline),
        try
            ok = setopts(Socket, [{send_timeout, remaining(Deadline)}]),
            ok = send(Socket, Wire),
            response(Socket, Deadline, Max)
        after close(Socket) end
    catch
        throw:response_too_large -> {error, response_too_large};
        throw:invalid_response -> {error, invalid_response};
        _:_ -> {error, unavailable}
    end.

authority(production) -> ~"firestore.googleapis.com";
authority({emulator, Port}) -> [~"127.0.0.1:", integer_to_binary(Port)].

connect(production, Deadline) ->
    {ok, _} = application:ensure_all_started(ssl),
    Options = [{verify, verify_peer}, {cacerts, public_key:cacerts_get()},
        {server_name_indication, ?HOST},
        {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}
        | socket_options()],
    socket(ssl, ssl:connect(?HOST, 443, Options, remaining(Deadline)));
connect({emulator, Port}, Deadline) ->
    socket(gen_tcp, gen_tcp:connect({127, 0, 0, 1}, Port, socket_options(), remaining(Deadline))).

socket_options() -> [binary, {active, false}, {send_timeout_close, true}].

socket(Module, {ok, Socket}) -> {ok, {Module, Socket}};
socket(_, {error, _}) -> {error, unavailable}.

setopts({ssl, Socket}, Options) -> ssl:setopts(Socket, Options);
setopts({gen_tcp, Socket}, Options) -> inet:setopts(Socket, Options).

send({Module, Socket}, Data) -> Module:send(Socket, Data).

read({Module, Socket}, Deadline) -> Module:recv(Socket, 0, remaining(Deadline)).

close({ssl, Socket}) -> ssl:close(Socket, 0);
close({gen_tcp, Socket}) -> gen_tcp:close(Socket).

remaining(Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        N when N > 0 -> N;
        _ -> throw(unavailable)
    end.

response(Socket, Deadline, Max) ->
    {Head, Buffer} = until(Socket, Deadline, <<>>, ~"\r\n\r\n", 65536),
    [StatusLine | Lines] = binary:split(Head, ~"\r\n", [global]),
    Headers = headers(Lines),
    case status(StatusLine) of
        N when N >= 300, N < 400 -> {error, unavailable};
        N when N < 200 -> throw(invalid_response);
        204 -> {ok, 204, <<>>};
        Status ->
            Bytes = body(Socket, Deadline, Headers, Buffer, Max),
            _ = remaining(Deadline),
            {ok, Status, Bytes}
    end.

status(Line) ->
    case binary:split(Line, ~" ", [global]) of
        [Version, Digits | _] when Version =:= ~"HTTP/1.1"; Version =:= ~"HTTP/1.0" ->
            N = integer(Digits),
            case byte_size(Digits) =:= 3 andalso N >= 100 andalso N < 600 of
                true -> N;
                false -> throw(invalid_response)
            end;
        _ -> throw(invalid_response)
    end.

headers(Lines) ->
    lists:foldl(fun(Line, Acc) ->
        case binary:split(Line, ~":") of
            [Name, Value] when Name =/= <<>> ->
                Lower = string:lowercase(Name),
                case maps:is_key(Lower, Acc) of
                    true when Lower =:= ~"content-length"; Lower =:= ~"transfer-encoding" ->
                        throw(invalid_response);
                    _ -> Acc#{Lower => string:trim(Value)}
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
    N = try binary_to_integer(Size, 16) catch _:_ -> throw(invalid_response) end,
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
    case read(Socket, Deadline) of
        {ok, Next} -> closed_body(Socket, Deadline, <<Buffer/binary, Next/binary>>, Max);
        {error, closed} -> Buffer;
        {error, _} -> throw(unavailable)
    end.

take(_Socket, _Deadline, Buffer, N) when byte_size(Buffer) >= N ->
    <<Data:N/binary, Rest/binary>> = Buffer, {Data, Rest};
take(Socket, Deadline, Buffer, N) ->
    Next = more(Socket, Deadline),
    take(Socket, Deadline, <<Buffer/binary, Next/binary>>, N).

until(Socket, Deadline, Buffer, Separator, Max) ->
    _ = remaining(Deadline),
    case binary:match(Buffer, Separator) of
        {N, Size} when N =< Max ->
            <<Data:N/binary, _:Size/binary, Rest/binary>> = Buffer, {Data, Rest};
        _ when byte_size(Buffer) > Max -> throw(invalid_response);
        _ ->
            Next = more(Socket, Deadline),
            until(Socket, Deadline, <<Buffer/binary, Next/binary>>, Separator, Max)
    end.

more(Socket, Deadline) ->
    case read(Socket, Deadline) of
        {ok, Data} -> Data;
        {error, closed} -> throw(invalid_response);
        {error, _} -> throw(unavailable)
    end.

integer(Bin) ->
    case re:run(Bin, ~S"\A[0-9]{1,15}\z", [{capture, none}]) of
        match -> binary_to_integer(Bin);
        _ -> throw(invalid_response)
    end.

cap(N, Max) when N > Max -> throw(response_too_large);
cap(N, _) when N < 0 -> throw(invalid_response);
cap(_, _) -> ok.
