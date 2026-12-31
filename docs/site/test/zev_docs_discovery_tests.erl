-module(zev_docs_discovery_tests).
-include_lib("eunit/include/eunit.hrl").

docs_config_override_and_discovery_test() ->
    {ok, _} = zev:start(zev_docs, #{port => 0, static => #{prefix => <<"/assets">>}}),
    try
        Port = zev:port(zev_docs),
        {200, _, Body} = request(Port, <<"GET">>, <<"/">>),
        ?assertNotEqual(nomatch, binary:match(Body, <<"href=\"/assets/built/tailwind.css\"">>)),
        ?assertEqual(nomatch, binary:match(Body, <<"href=\"/static/built/tailwind.css\"">>)),
        ?assertMatch({200, _, _}, request(Port, <<"GET">>, <<"/assets/built/tailwind.css">>)),
        ?assertMatch({200, _, <<>>}, request(Port, <<"HEAD">>, <<"/assets/built/tailwind.css">>)),
        ?assertMatch({404, _, _}, request(Port, <<"GET">>, <<"/static/built/tailwind.css">>)),
        ?assertMatch({405, _, _}, request(Port, <<"POST">>, <<"/assets/built/tailwind.css">>))
    after ok = zev:stop(zev_docs)
    end.

request(Port, Method, Path) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 2000),
    try
        ok = gen_tcp:send(Socket, [Method, <<" ">>, Path,
            <<" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n">>]),
        [Head, Body] = binary:split(receive_all(Socket, []), <<"\r\n\r\n">>),
        [Status | Lines] = binary:split(Head, <<"\r\n">>, [global]),
        [_, Code | _] = binary:split(Status, <<" ">>, [global]),
        Headers = maps:from_list([begin [K,V] = binary:split(L, <<": ">>), {K,V} end || L <- Lines]),
        {binary_to_integer(Code), Headers, Body}
    after gen_tcp:close(Socket)
    end.

receive_all(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 2000) of
        {ok, Data} -> receive_all(Socket, [Data | Acc]);
        {error, closed} -> iolist_to_binary(lists:reverse(Acc));
        Error -> error(Error)
    end.
