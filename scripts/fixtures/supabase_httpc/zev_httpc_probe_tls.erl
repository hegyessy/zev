-module(zev_httpc_probe_tls).
-moduledoc false.
-export([with_server/2, with_server/3, reply/2]).

%% Public localhost certificates; no real Supabase endpoint or credentials.
-doc false.
with_server(Handler, Fun) -> with_server(Handler, #{}, Fun).
-doc false.
with_server(Handler, Options, Fun) ->
    {ok, _} = application:ensure_all_started(ssl),
    Root = os:getenv("ZEV_HTTPC_PROBE_ROOT"),
    Dir = filename:join(Root, "apps/zev_supabase/test/fixtures"),
    {ok, Listener} = ssl:listen(0, [binary, {active, false}, {reuseaddr, true},
        {ip, {127, 0, 0, 1}}, {certfile, filename:join(Dir, "localhost.crt")},
        {keyfile, filename:join(Dir, "localhost.key")}]),
    {ok, {_, Port}} = ssl:sockname(Listener),
    {Acceptor, Monitor} = spawn_monitor(fun() ->
        process_flag(trap_exit, true),
        accept(Listener, Handler, [])
    end),
    try
        Client = zev_supabase:new(maps:merge(#{url => iolist_to_binary([~"https://localhost:",
            integer_to_binary(Port)]), key => ~"sb_publishable_test",
            cacertfile => filename:join(Dir, "ca.crt")}, Options)),
        Fun(Client)
    after
        ssl:close(Listener),
        Acceptor ! stop,
        receive {'DOWN', Monitor, process, Acceptor, normal} -> ok;
                {'DOWN', Monitor, process, Acceptor, Why} -> error({fixture_failed, Why})
        after 4000 ->
            exit(Acceptor, kill),
            receive {'DOWN', Monitor, process, Acceptor, _} -> ok end,
            error(fixture_cleanup_timeout)
        end
    end.

accept(Listener, Handler, Workers) ->
    receive
        stop -> stop_workers(Workers);
        {'EXIT', Worker, _} -> accept(Listener, Handler, lists:delete(Worker, Workers))
    after 0 ->
        case ssl:transport_accept(Listener, 50) of
            {ok, Socket} ->
                Worker = spawn_link(fun() ->
                    receive ready -> serve(Socket, Handler) end
                end),
                ok = ssl:controlling_process(Socket, Worker),
                Worker ! ready,
                accept(Listener, Handler, [Worker | Workers]);
            {error, timeout} -> accept(Listener, Handler, Workers);
            {error, closed} -> stop_workers(Workers)
        end
    end.

stop_workers(Workers) ->
    Monitors = [{Pid, monitor(process, Pid)} || Pid <- Workers],
    lists:foreach(fun(Pid) -> exit(Pid, shutdown) end, Workers),
    lists:foreach(fun({Pid, Ref}) ->
        receive {'DOWN', Ref, process, Pid, _} -> ok after 1000 -> exit(Pid, kill) end
    end, Monitors).

serve(Socket, Handler) ->
    try
        case ssl:handshake(Socket, 2000) of
            {ok, TLS} ->
                Deadline = erlang:monotonic_time(millisecond) + 3000,
                Request = read_request(TLS, <<>>, Deadline),
                case Handler(Request) of
                    {stream, Stream} -> Stream(TLS);
                    Response -> ssl:send(TLS, Response)
                end;
            {error, _} -> ok
        end
    catch _:_ -> ok
    after ssl:close(Socket, 0) end.

read_request(Socket, Buffer, Deadline) when byte_size(Buffer) =< 1114112 ->
    case binary:match(Buffer, ~"\r\n\r\n") of
        {At, 4} when At =< 65536 ->
            <<Head:At/binary, _:4/binary, Body/binary>> = Buffer,
            [_ | Lines] = binary:split(Head, ~"\r\n", [global]),
            Lengths = [binary_to_integer(string:trim(Value)) || Line <- Lines,
                [Name, Value] <- [binary:split(Line, ~":")],
                string:lowercase(Name) =:= ~"content-length"],
            Length = case Lengths of [] -> 0; [N] when N >= 0, N =< 1048576 -> N end,
            case byte_size(Body) >= Length of
                true -> <<Head/binary, "\r\n\r\n", (binary:part(Body, 0, Length))/binary>>;
                false -> read_more(Socket, Buffer, Deadline)
            end;
        nomatch when byte_size(Buffer) =< 65536 -> read_more(Socket, Buffer, Deadline)
    end.

read_more(Socket, Buffer, Deadline) ->
    Remaining = Deadline - erlang:monotonic_time(millisecond),
    true = Remaining > 0,
    {ok, Next} = ssl:recv(Socket, 0, Remaining),
    read_request(Socket, <<Buffer/binary, Next/binary>>, Deadline).

-doc false.
reply(Status, JSON) ->
    Body = case Status of 204 -> <<>>; _ -> iolist_to_binary(json:encode(JSON)) end,
    [~"HTTP/1.1 ", integer_to_binary(Status), ~" Response\r\nContent-Type: application/json\r\nContent-Length: ",
     integer_to_binary(byte_size(Body)), ~"\r\nConnection: close\r\n\r\n", Body].
