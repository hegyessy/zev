-module(zev_supabase_web_test_tls).
-export([with_server/2, with_server/3, reply/2]).

%% The certificate and key are public, test-only localhost fixtures.
with_server(Handler, Fun) -> with_server(Handler, #{}, Fun).
with_server(Handler, Options, Fun) ->
    {ok, _} = application:ensure_all_started(ssl),
    Dir = filename:join(filename:dirname(?FILE), "fixtures"),
    Cert = filename:join(Dir, "localhost.crt"),
    {ok, Listener} = ssl:listen(0, [binary, {active, false}, {reuseaddr, true},
        {ip, {127, 0, 0, 1}}, {certfile, Cert}, {keyfile, filename:join(Dir, "localhost.key")}]),
    {ok, {_, Port}} = ssl:sockname(Listener),
    {Acceptor, Monitor} = spawn_monitor(fun() -> accept(Listener, Handler) end),
    Client = zev_supabase:new(maps:merge(#{url => iolist_to_binary([~"https://localhost:",
        integer_to_binary(Port)]), key => ~"sb_publishable_test",
        cacertfile => filename:join(Dir, "ca.crt")}, Options)),
    try Fun(Client)
    after
        ssl:close(Listener),
        exit(Acceptor, shutdown),
        receive {'DOWN', Monitor, process, Acceptor, _} -> ok end
    end.

accept(Listener, Handler) ->
    case ssl:transport_accept(Listener) of
        {ok, Socket} ->
            Worker = spawn_link(fun() ->
                receive ready -> serve(Socket, Handler) end
            end),
            ok = ssl:controlling_process(Socket, Worker),
            Worker ! ready,
            accept(Listener, Handler);
        {error, closed} -> ok
    end.

serve(Socket, Handler) ->
    try
        case ssl:handshake(Socket, 2000) of
            {ok, TLS} ->
                Request = read_request(TLS, <<>>),
                case Handler(Request) of
                    {stream, Stream} -> Stream(TLS);
                    Response -> ssl:send(TLS, Response)
                end;
            {error, _} -> ok
        end
    after ssl:close(Socket) end.

read_request(Socket, Buffer) ->
    case binary:match(Buffer, ~"\r\n\r\n") of
        {At, 4} ->
            <<Head:At/binary, _:4/binary, Body/binary>> = Buffer,
            {match, [Length]} = re:run(Head, ~S"Content-Length: ([0-9]+)", [{capture, [1], binary}]),
            case byte_size(Body) >= binary_to_integer(Length) of
                true -> Buffer;
                false -> read_more(Socket, Buffer)
            end;
        nomatch -> read_more(Socket, Buffer)
    end.
read_more(Socket, Buffer) ->
    {ok, Next} = ssl:recv(Socket, 0, 2000),
    read_request(Socket, <<Buffer/binary, Next/binary>>).

reply(Status, JSON) ->
    Body = case Status of 204 -> <<>>; _ -> iolist_to_binary(json:encode(JSON)) end,
    [~"HTTP/1.1 ", integer_to_binary(Status), ~" Response\r\nContent-Type: application/json\r\nContent-Length: ",
     integer_to_binary(byte_size(Body)), ~"\r\nConnection: close\r\n\r\n", Body].
