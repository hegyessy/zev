-module(zev_libsql_http_tests).
-include_lib("eunit/include/eunit.hrl").

options_test() ->
    [?assertEqual({error, invalid_options}, zev_libsql_http:open(#{url => URL})) ||
        URL <- [~"http://example.org", ~"http://localhost.example.org", ~"https://user@example.com",
                ~"https://example.com?token=x", ~"https://example.com/path", ~"https://example.com\n", ~"not a URL"]],
    ?assertEqual({error, invalid_options},
        zev_libsql_http:open(#{url => ~"https://example.com", token => ~"no-inline-secrets"})).

framing_test() ->
    Bad = {error, unavailable},
    [begin
        R = reply(Response),
        ?assertEqual(Bad, R)
    end || Response <- ["Content-Length: 1\r\n\r\n{", "Content-Length: 10485761\r\n\r\n",
                        "Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}",
                        "Transfer-Encoding: chunked\r\n\r\nA00001\r\n",
                        "Content-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n{}"]],
    ?assertEqual({ok, #{}}, reply("Transfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n")).

reply(Response) ->
    {ok, L} = gen_tcp:listen(0, [binary, {ip, {127,0,0,1}}, {active, false}]),
    {ok, Port} = inet:port(L),
    spawn_link(fun() ->
        {ok, S} = gen_tcp:accept(L, 2000),
        {ok, _} = gen_tcp:recv(S, 0, 2000),
        ok = gen_tcp:send(S, ["HTTP/1.1 200 OK\r\n", Response]),
        gen_tcp:close(S)
    end),
    URL = <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>,
    {ok, Db} = zev_libsql_http:open(#{url => URL}),
    try zev_libsql_http:post(Db, #{}, query)
    after zev_libsql_http:close(Db), gen_tcp:close(L) end.
