-module(zev_supabase_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("public_key/include/public_key.hrl").

configuration_test() ->
    Base = #{url => ~"https://example.supabase.co", key => ~"sb_publishable_test"},
    ?assert(is_map(zev_supabase:new(Base))),
    ?assertEqual(nomatch, binary:match(iolist_to_binary(io_lib:format("~p", [zev_supabase:new(Base)])),
                                      ~"sb_publishable_test")),
    lists:foreach(fun(URL) ->
        ?assertError({invalid_option, supabase, url, expected_https_origin}, zev_supabase:new(Base#{url => URL}))
    end, [~"http://example.com", ~"https://user@example.com", ~"https://example.com/rest/v1",
           ~"https://example.com?x", ~"https://example.com#x", ~"https://example.com\r\nx"]),
    lists:foreach(fun(Key) ->
        ?assertError({invalid_option, supabase, key, expected_supabase_key}, zev_supabase:new(Base#{key => Key}))
    end, [~"eyJlegacy", ~"sb_secret_", ~"sb_publishable_bad\r\nx"]),
    ?assertError({invalid_option, supabase, timeout, expected_positive_integer}, zev_supabase:new(Base#{timeout => 0})),
    try zev_supabase:new(Base#{url => ~"http://invalid.test", key => ~"sb_secret_private"})
    catch error:Reason:Stack ->
        ?assertEqual(nomatch, binary:match(iolist_to_binary(io_lib:format("~p ~p", [Reason, Stack])),
                                          ~"sb_secret_private"))
    end.

credentials_and_query_test() ->
    Owner = self(),
    Handler = fun(Request) -> Owner ! {request, Request}, zev_supabase_test_tls:reply(200, []) end,
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        ?assertEqual({ok, 200, []}, zev_supabase:request(Client, get, ~"/rest/v1/todos",
            [{~"owner_id", ~"eq.a&b"}], {user, ~"alice.jwt"}, undefined)),
        receive {request, A} ->
            ?assertMatch({_, _}, binary:match(A, ~"owner_id=eq.a%26b")),
            ?assertMatch({_, _}, binary:match(A, ~"apikey: sb_publishable_test\r\n")),
            ?assertMatch({_, _}, binary:match(A, ~"Authorization: Bearer alice.jwt\r\n"))
        end,
        ?assertEqual({ok, 200, []}, zev_supabase:request(Client, get, ~"/rest/v1/todos", [], anonymous, undefined)),
        receive {request, B} -> ?assertEqual(nomatch, binary:match(B, ~"Authorization:")) end,
        ?assertEqual({ok, 200, []}, zev_supabase:request(Client, patch, ~"/rest/v1/todos", [],
                                                       {user, ~"bob.jwt"}, #{})),
        receive {request, C} ->
            ?assertMatch({_, _}, binary:match(C, ~"Authorization: Bearer bob.jwt\r\n")),
            ?assertMatch({_, _}, binary:match(C, ~"Prefer: return=representation\r\n")),
            ?assertEqual(nomatch, binary:match(C, ~"alice.jwt"))
        end,
        ?assertEqual({error, invalid_request}, zev_supabase:request(Client, get, ~"https://evil.test", [], anonymous, undefined)),
        ?assertEqual({error, invalid_request}, zev_supabase:request(Client, get, ~"/auth/v1/user", [],
                                                        {user, ~"bad\r\nInjected: yes"}, undefined))
    end),
    zev_supabase_test_tls:with_server(Handler, #{key => ~"sb_secret_test"}, fun(Client) ->
        ?assertEqual({ok, 200, []}, zev_supabase:request(Client, get, ~"/rest/v1/todos", [], server, undefined)),
        receive {request, S} ->
            ?assertMatch({_, _}, binary:match(S, ~"apikey: sb_secret_test\r\n")),
            ?assertEqual(nomatch, binary:match(S, ~"Authorization:"))
        end,
        ?assertEqual({error, invalid_request}, zev_supabase:request(Client, get, ~"/rest/v1/todos", [], anonymous, undefined))
    end).

concurrent_credentials_test() ->
    Handler = fun(Request) ->
        {match, [Token]} = re:run(Request, ~S"Authorization: Bearer ([^\r]+)", [{capture, [1], binary}]),
        zev_supabase_test_tls:reply(200, #{~"token" => Token})
    end,
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        Owner = self(),
        lists:foreach(fun(Token) -> spawn(fun() ->
            Owner ! {done, Token, zev_supabase:request(Client, get, ~"/rest/v1/todos", [], {user, Token}, undefined)}
        end) end, [~"alice.jwt", ~"bob.jwt"]),
        lists:foreach(fun(Token) ->
            receive {done, Token, Result} -> ?assertEqual({ok, 200, #{~"token" => Token}}, Result)
            after 1000 -> error(missing_result) end
        end, [~"alice.jwt", ~"bob.jwt"])
    end).

response_framing_test() ->
    check(~"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n[]", #{}, {ok, 200, []}),
    Header = ~"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n[]\r\n0\r\n",
    check(<<Header/binary, "X-Count: 0\r\n\r\n">>, #{}, {ok, 200, []}),
    check(<<Header/binary, "Bad Name: v\r\n\r\n">>, #{}, {error, invalid_response}),
    Large = binary:copy(~"x", 65537),
    check(<<"HTTP/1.1 200 OK\r\nX-Large: ", Large/binary, "\r\n\r\n[]">>, #{}, {error, invalid_response}).

response_bounds_test() ->
    check(~"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n", #{max_body => 10}, {error, response_too_large}),
    check(~"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n6\r\n[1,2,3\r\n2\r\n]\n\r\n0\r\n\r\n",
          #{max_body => 7}, {error, response_too_large}),
    check(~"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\n[1]\r\n0\r\n\r\n", #{}, {ok, 200, [1]}),
    check(~"HTTP/1.1 200 OK\r\n\r\n12345678901", #{max_body => 10}, {error, response_too_large}),
    check(~"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n{}", #{}, {error, invalid_response}),
    check(~"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nnot json!", #{}, {error, invalid_response}),
    check(~"HTTP/1.1 503 Busy\r\nContent-Length: 9\r\n\r\nnot json!", #{}, {ok, 503, null}),
    check(~"HTTP/1.1 401 Denied\r\nContent-Length: 100\r\n\r\n", #{max_body => 10}, {error, response_too_large}),
    check(~"HTTP/1.1 302 Redirect\r\nLocation: https://evil.test\r\nContent-Length: 0\r\n\r\n",
          #{}, {error, unavailable}).

deadline_test() ->
    Stream = fun(Socket) ->
        ssl:send(Socket, ~"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n"),
        lists:foreach(fun(C) -> timer:sleep(40), ssl:send(Socket, <<C>>) end, "[123]")
    end,
    zev_supabase_test_tls:with_server(fun(_) -> {stream, Stream} end, #{timeout => 120}, fun(Client) ->
        Start = erlang:monotonic_time(millisecond),
        ?assertEqual({error, unavailable}, req(Client)),
        ?assert(erlang:monotonic_time(millisecond) - Start < 350)
    end).

certificate_test() ->
    zev_supabase_test_tls:with_server(fun(_) -> zev_supabase_test_tls:reply(200, []) end, fun(Client) ->
        ?assertEqual({error, unavailable}, req(Client#{trust => system})),
        ?assertEqual({error, unavailable}, req(Client#{host => ~"127.0.0.1"}))
    end).

auth_test() ->
    Owner = self(),
    Handler = fun(Request) ->
        Owner ! {auth_request, Request},
        case binary:match(Request, ~"/auth/v1/user") of
            {_, _} -> zev_supabase_test_tls:reply(200, #{~"id" => ~"11111111-1111-1111-1111-111111111111",
                                                       ~"user_metadata" => #{~"admin" => true}});
            nomatch -> case binary:match(Request, ~"/auth/v1/logout") of
                {_, _} -> zev_supabase_test_tls:reply(204, null);
                nomatch -> zev_supabase_test_tls:reply(200, #{~"access_token" => ~"access.jwt",
                    ~"refresh_token" => ~"refresh", ~"expires_in" => 3600})
            end
        end
    end,
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        ?assertMatch({ok, #{~"access_token" := ~"access.jwt", ~"expires_at" := _}},
                     zev_supabase_auth:sign_in(Client, ~"person@example.com", ~"password")),
        receive {auth_request, Login} -> ?assertMatch({_, _}, binary:match(Login, ~"grant_type=password")) end,
        ?assertMatch({ok, _}, zev_supabase_auth:refresh(Client, ~"refresh")),
        receive {auth_request, Refresh} -> ?assertMatch({_, _}, binary:match(Refresh, ~"grant_type=refresh_token")) end,
        ?assertEqual({ok, ~"11111111-1111-1111-1111-111111111111"}, zev_supabase_auth:user(Client, ~"access.jwt")),
        receive {auth_request, _} -> ok end,
        ?assertEqual(ok, zev_supabase_auth:sign_out(Client, ~"access.jwt")),
        receive {auth_request, Logout} -> ?assertMatch({_, _}, binary:match(Logout, ~"scope=local")) end
    end),
    zev_supabase_test_tls:with_server(fun(_) -> zev_supabase_test_tls:reply(400,
        #{~"message" => ~"password secret provider detail"}) end, fun(Client) ->
        ?assertEqual({error, unauthorized}, zev_supabase_auth:sign_in(Client, ~"person", ~"secret"))
    end).

check(Response, Options, Expected) ->
    zev_supabase_test_tls:with_server(fun(_) -> Response end, Options,
        fun(Client) -> ?assertEqual(Expected, req(Client)) end).
req(Client) -> zev_supabase:request(Client, get, ~"/rest/v1/todos", [], anonymous, undefined).

malformed_provider_test_() -> {timeout, 20, fun() ->
    lists:foreach(fun(Fields) ->
        check(iolist_to_binary([~"HTTP/1.1 200 OK\r\n", Fields]), #{}, {error, invalid_response})
    end, [
        ~"Content-Length: 2\r\nCONTENT-LENGTH: 2\r\n\r\n{}",
        ~"Content-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n{}",
        ~"Transfer-Encoding: chunked\r\ntransfer-encoding: chunked\r\n\r\n",
        ~"Transfer-Encoding: gzip\r\n\r\n",
        ~"Transfer-Encoding: chunked\r\n\r\n+2\r\n{}\r\n0\r\n\r\n",
        ~"Transfer-Encoding: chunked\r\n\r\n2\r\n{}xx0\r\n\r\n",
        ~"Content-Length: 2\n\r\n\r\n{}",
        ~"Bad Name: v\r\n\r\n{}",
        <<255, ": v\r\n\r\n{}">>,
        <<"X-Test: ", 255, "\r\n\r\n{}">>
    ]),
    check(~"HTTP/1.1 200\n\r\nContent-Length: 2\r\n\r\n{}", #{}, {error, invalid_response})
end}.

invalid_inputs_test() ->
    lists:foreach(fun({Email, Password}) ->
        ?assertEqual({error, unauthorized}, zev_supabase_auth:sign_in(#{}, Email, Password))
    end, [{<<>>, ~"p"}, {~"a", <<>>}, {<<255>>, ~"p"}, {~"a", <<255>>},
          {binary:copy(~"e", 321), ~"p"}, {~"a", binary:copy(~"p", 4097)}]).

ip_literal_test() ->
    [begin
        ip_literal(Family, 1, {ok, 200, []}),
        ip_literal(Family, 2, {error, unavailable})
    end || Family <- [inet, inet6]].

ip_literal(Family, Last, Expected) ->
    {Loopback, Host, SAN} = case Family of
        inet -> {{127,0,0,1}, ~"127.0.0.1", <<127,0,0,Last>>};
        inet6 -> {{0,0,0,0,0,0,0,1}, ~"[::1]", <<Last:128>>}
    end,
    {ok, _} = application:ensure_all_started(ssl),
    Alt = #'Extension'{extnID = ?'id-ce-subjectAltName', critical = false,
        extnValue = [{iPAddress, SAN}]},
    Key = {key, {namedCurve, secp256r1}},
    Cert = public_key:pkix_test_data(#{root => [Key, {digest, sha256}], intermediates => [],
        peer => [Key, {digest, sha256}, {extensions, [Alt]}]}),
    {ok, Listener} = ssl:listen(0, [Family, binary, {active, false}, {ip, Loopback} | Cert]),
    {ok, {_, Port}} = ssl:sockname(Listener),
    Authority = iolist_to_binary([Host, $:, integer_to_binary(Port)]),
    Client = zev_supabase:new(#{url => <<"https://", Authority/binary>>,
        key => ~"sb_publishable_test", cacerts => proplists:get_value(cacerts, Cert)}),
    Parent = self(),
    Server = spawn_link(fun() ->
        {ok, S} = ssl:transport_accept(Listener, 2000),
        case ssl:handshake(S, 2000) of
            {ok, TLS} ->
                {ok, Request} = ssl:recv(TLS, 0, 2000),
                Parent ! {self(), Request},
                ok = ssl:send(TLS, zev_supabase_test_tls:reply(200, [])),
                ssl:close(TLS);
            {error, _} -> Parent ! {self(), denied}
        end
    end),
    try
        ?assertEqual(Expected, req(Client)),
        receive
            {Server, denied} when Last =:= 2 -> ok;
            {Server, Data} when Last =:= 1 ->
                ?assertNotEqual(nomatch, binary:match(Data, <<"Host: ", Authority/binary, "\r\n">>))
        after 2000 -> error(missing_request) end
    after ssl:close(Listener) end.
