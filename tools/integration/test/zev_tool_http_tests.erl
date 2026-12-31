-module(zev_tool_http_tests).
-include_lib("eunit/include/eunit.hrl").

client_owner_death_test() ->
    Owner = self(),
    Worker = spawn(fun() ->
        Client = zev_tool_http:open(zev_http_owner_test),
        Owner ! {client, Client},
        receive die -> exit(test_failure) end
    end),
    receive {client, Client} ->
        Ref = monitor(process, Client), Worker ! die,
        receive {'DOWN', Ref, process, Client, _} -> ok after 3000 -> error(client_cleanup_timeout) end
    after 3000 -> error(client_start_timeout) end.

received_cookies_are_visible_before_return_test() ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {active, false}, {ip, {127, 0, 0, 1}}]),
    {ok, {_, Port}} = inet:sockname(Listen),
    Parent = self(),
    Server = spawn(fun() ->
        {ok, Socket} = gen_tcp:accept(Listen),
        read_request(Socket, <<>>), Parent ! ready,
        receive respond -> ok end,
        gen_tcp:send(Socket, <<"HTTP/1.1 200 OK\r\nSet-Cookie: sid=ordered; Path=/\r\n"
            "Connection: close\r\nContent-Length: 0\r\n\r\n">>),
        gen_tcp:close(Socket)
    end),
    Client = zev_tool_http:open(zev_http_cookie_order),
    Url = "http://127.0.0.1:" ++ integer_to_list(Port) ++ "/form",
    Worker = spawn(fun() -> Parent ! {response, zev_tool_http:request(Client, get, {Url, []}, [])} end),
    try
        receive ready -> ok after 3000 -> error(request_not_started) end,
        %% Delay cookie storage after the request has reached the wire.
        ok = sys:suspend(Client), Server ! respond,
        receive {response, Early} -> error({returned_before_cookie_storage, Early}) after 100 -> ok end,
        ok = sys:resume(Client),
        receive {response, Response} -> ?assertMatch({ok, {{_, 200, _}, _, <<>>}}, Response)
        after 3000 -> error(response_not_returned) end,
        {"cookie", Cookie} = httpc:cookie_header(Url, zev_http_cookie_order),
        ?assertNotEqual(nomatch, binary:match(list_to_binary(Cookie), <<"sid=ordered">>))
    after
        sys:resume(Client), zev_tool_http:close(Client), gen_tcp:close(Listen),
        exit(Server, kill), exit(Worker, kill)
    end.

isolated_clients_and_wire_responses_test() ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {active, false}, {ip, {127, 0, 0, 1}}, {reuseaddr, true}]),
    {ok, {_, Port}} = inet:sockname(Listen),
    Server = spawn(fun() -> serve(Listen) end),
    A = zev_tool_http:open(zev_http_test_a), B = zev_tool_http:open(zev_http_test_b),
    Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    Get = fun(Client, Path, Options) -> zev_tool_http:request(Client, get, {Base ++ Path, []}, Options) end,
    try
        ?assertMatch({ok, {{_, 200, _}, _, <<"issued">>}}, Get(A, "/cookie", [])),
        {"cookie", Cookie} = httpc:cookie_header(Base ++ "/echo", zev_http_test_a),
        ?assertNotEqual(nomatch, binary:match(list_to_binary(Cookie), <<"sid=client-a">>)),
        {ok, {{_, 200, _}, _, Echo}} = Get(A, "/echo", []),
        ?assertNotEqual(nomatch, binary:match(Echo, <<"sid=client-a">>)),
        {ok, {{_, 200, _}, _, Other}} = Get(B, "/echo", []),
        ?assertEqual(nomatch, binary:match(Other, <<"sid=client-a">>)),
        ?assertMatch({ok, {{_, 302, _}, _, <<>>}}, Get(A, "/redirect", [])),
        ?assertMatch({ok, {{_, 200, _}, _, _}}, Get(A, "/redirect", [{autoredirect, true}])),
        {ok, {{_, 200, _}, Headers, Encoded}} = Get(A, "/encoded", []),
        ?assertEqual("gzip", proplists:get_value("content-encoding", Headers)),
        ?assertEqual(<<"wire bytes">>, zlib:gunzip(Encoded)),
        ?assertMatch({ok, {{_, 403, _}, _, <<"denied">>}}, Get(A, "/failure", [])),
        %% Cookie replays must not accept replacement cookies from responses.
        ok = httpc:set_options([{cookies, disabled}], B),
        {ok, [{cookies, disabled}]} = httpc:get_options([cookies], B),
        ?assertMatch({ok, {{_, 200, _}, _, <<"issued">>}}, Get(B, "/cookie", [])),
        {ok, {{_, 200, _}, _, NoCookies}} = Get(B, "/echo", []),
        ?assertEqual(nomatch, binary:match(NoCookies, <<"sid=client-a">>)),
        {ok, {{_, 200, _}, _, Form}} = zev_tool_http:post_form(A, Base ++ "/echo",
            [{<<"name">>, <<"Ada & Å"/utf8>>}, {<<"note">>, <<>>}], [{"origin", Base}], []),
        ?assertNotEqual(nomatch, binary:match(Form, <<"name=Ada+%26+%C3%85&note=">>)),
        ?assertNotEqual(nomatch, binary:match(Form, <<"sid=client-a">>)),
        ?assertMatch({error, timeout}, Get(A, "/slow", [{timeout, 50}]))
    after
        zev_tool_http:close(A), zev_tool_http:close(B),
        gen_tcp:close(Listen), exit(Server, kill)
    end.

serve(Listen) ->
    case gen_tcp:accept(Listen) of
        {ok, Socket} ->
            Request = read_request(Socket, <<>>),
            [_, Path | _] = binary:split(Request, <<" ">>, [global]),
            {Status, Headers, Body} = case Path of
                <<"/cookie">> -> {200, "Set-Cookie: sid=client-a; Path=/\r\n", <<"issued">>};
                <<"/echo">> -> {200, "", Request};
                <<"/redirect">> -> {302, "Location: /echo\r\n", <<>>};
                <<"/encoded">> -> {200, "Content-Encoding: gzip\r\n", zlib:gzip(<<"wire bytes">>)};
                <<"/failure">> -> {403, "", <<"denied">>};
                <<"/slow">> -> timer:sleep(200), {200, "", <<>>}
            end,
            gen_tcp:send(Socket, ["HTTP/1.1 ", integer_to_list(Status), " Result\r\n", Headers,
                "Connection: close\r\nContent-Length: ", integer_to_list(byte_size(Body)), "\r\n\r\n", Body]),
            gen_tcp:close(Socket), serve(Listen);
        {error, closed} -> ok
    end.

read_request(Socket, Bytes) ->
    Complete = case binary:split(Bytes, <<"\r\n\r\n">>) of
        [Headers, Body] ->
            Length = case re:run(Headers, <<"content-length: ([0-9]+)">>,
                    [caseless, {capture, [1], binary}]) of
                {match, [Value]} -> binary_to_integer(Value);
                nomatch -> 0
            end,
            byte_size(Body) >= Length;
        _ -> false
    end,
    case Complete of
        true -> Bytes;
        false -> {ok, More} = gen_tcp:recv(Socket, 0, 3000), read_request(Socket, <<Bytes/binary, More/binary>>)
    end.
