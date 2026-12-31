-module(zev_cowboy_tests).
-include_lib("eunit/include/eunit.hrl").

http_test_() ->
    {setup, fun setup/0, fun cleanup/1, fun({_, Port}) -> [
        ?_test(get_and_head(Port)),
        ?_test(methods(Port)),
        ?_test(authentication(Port)),
        ?_test(path_security(Port)),
        ?_test(body_limits(Port)),
        ?_test(crash_isolation(Port))
    ] end}.

body_deadline_test_() ->
    %% Only the deliberately incomplete request needs a short body deadline.
    {setup, fun() -> setup(zev_http_deadline_test, #{body_timeout_ms => 150}) end,
        fun cleanup/1, fun({_, Port}) -> ?_test(body_deadline(Port)) end}.

handler_idle_deadline_test_() ->
    [begin
        {setup, fun() -> setup(Name, #{idle_timeout_ms => Timeout}) end,
            fun cleanup/1, fun({_, Port}) -> ?_test(begin
                {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 1000),
                try
                    ok = gen_tcp:send(Socket, ~"GET /slow HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n"),
                    Raw = receive_all(Socket, []),
                    case Expected of
                        closed -> ?assertEqual(<<>>, Raw);
                        ok -> ?assertMatch({200, _, ~"finished"}, parse_response(Raw))
                    end
                after gen_tcp:close(Socket) end
            end) end}
    end || {Name, Timeout, Expected} <-
        [{zev_http_short_idle, 50, closed}, {zev_http_long_idle, 1000, ok}]].

setup() ->
    setup(zev_http_test, #{}).

setup(Listener, Options) ->
    {ok, _} = application:ensure_all_started(zev_web),
    Auth = fun(#{request := #{headers := Headers}} = Req, Next) ->
        case maps:get(<<"authorization">>, Headers, <<>>) of
            <<"Bearer test">> -> Next(Req);
            _ -> zev_http:text(401, <<"Unauthorized">>)
        end
    end,
    App = zev_web:compile([
        {get, <<"/health">>, fun(_) -> zev_http:text(<<"ok">>) end},
        {get, <<"/hello/:name">>, fun(R) -> zev_http:text(zev_http:param(<<"name">>, R)) end},
        {get, <<"/private">>, [Auth], fun(_) -> zev_http:text(<<"private">>) end},
        {post, <<"/echo">>, fun(#{request := #{body := B}}) -> zev_http:text(B) end},
        {get, ~"/slow", fun(_) -> timer:sleep(200), zev_http:text(~"finished") end},
        {get, <<"/crash">>, fun(_) -> error(secret) end}
    ]),
    {ok, _} = zev_cowboy:start(Listener, App,
        maps:merge(#{port => 0, max_body_bytes => 8}, Options)),
    {{127, 0, 0, 1}, Port} = zev_cowboy:addr(Listener),
    ?assert(Port > 0),
    {Listener, Port}.

cleanup({Listener, _}) -> ok = zev_cowboy:stop(Listener).

get_and_head(Port) ->
    {200, Headers, <<"ok">>} = request(Port, <<"GET">>, <<"/health">>, [], <<>>),
    ?assertEqual(<<"nosniff">>, maps:get(<<"x-content-type-options">>, Headers)),
    {200, HeadHeaders, Body} = request(Port, <<"HEAD">>, <<"/health">>, [], <<>>),
    ?assertEqual(<<>>, Body),
    ?assertEqual(<<"2">>, maps:get(<<"content-length">>, HeadHeaders)).

methods(Port) ->
    {405, Headers, _} = request(Port, <<"POST">>, <<"/health">>, [], <<>>),
    ?assertEqual(<<"GET, HEAD, OPTIONS">>, maps:get(<<"allow">>, Headers)),
    ?assertMatch({204, _, <<>>}, request(Port, <<"OPTIONS">>, <<"/health">>, [], <<>>)),
    ?assertMatch({404, _, _}, request(Port, <<"GET">>, <<"/missing">>, [], <<>>)).

authentication(Port) ->
    ?assertMatch({401, _, _}, request(Port, <<"GET">>, <<"/private">>, [], <<>>)),
    ?assertMatch({200, _, <<"private">>}, request(Port, <<"GET">>, <<"/private">>,
        [<<"authorization: Bearer test\r\n">>], <<>>)).

path_security(Port) ->
    ?assertMatch({200, _, <<"Ada Lovelace">>},
        request(Port, <<"GET">>, <<"/hello/Ada%20Lovelace">>, [], <<>>)),
    lists:foreach(fun(Path) ->
        ?assertMatch({400, _, _}, request(Port, <<"GET">>, Path, [], <<>>))
    end, [<<"/hello/%2f">>, <<"/hello/%00">>, <<"/hello/%xx">>, <<"/hello/%2e%2e">>]).

body_limits(Port) ->
    ?assertMatch({200, _, <<"12345678">>}, request(Port, <<"POST">>, <<"/echo">>,
        [<<"content-length: 8\r\n">>], <<"12345678">>)),
    ?assertMatch({413, _, _}, request(Port, <<"POST">>, <<"/echo">>,
        [<<"content-length: 9\r\n">>], <<"123456789">>)),
    ?assertMatch({200, _, <<"12345678">>}, request(Port, <<"POST">>, <<"/echo">>,
        [<<"transfer-encoding: chunked\r\n">>], <<"4\r\n1234\r\n4\r\n5678\r\n0\r\n\r\n">>)),
    ?assertMatch({413, _, _}, request(Port, <<"POST">>, <<"/echo">>,
        [<<"transfer-encoding: chunked\r\n">>], <<"4\r\n1234\r\n5\r\n56789\r\n0\r\n\r\n">>)).

body_deadline(Port) ->
    %% Announce a body, then never finish it. The absolute body deadline fires.
    ?assertMatch({408, _, _}, request(Port, <<"POST">>, <<"/echo">>,
        [<<"content-length: 8\r\n">>], <<"1">>)).

crash_isolation(Port) ->
    {500, Headers, <<"Internal Server Error">>} = request(Port, <<"GET">>, <<"/crash">>, [], <<>>),
    ?assert(byte_size(maps:get(<<"x-zev-error-id">>, Headers)) > 0),
    ?assertMatch({500, #{<<"x-zev-error-id">> := _}, <<>>},
        request(Port, <<"HEAD">>, <<"/crash">>, [], <<>>)),
    ?assertMatch({200, _, <<"ok">>}, request(Port, <<"GET">>, <<"/health">>, [], <<>>)).

request(Port, Method, Path, Headers, Body) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 2000),
    try
        ok = gen_tcp:send(Socket, [Method, <<" ">>, Path,
            <<" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n">>, Headers, <<"\r\n">>, Body]),
        parse_response(receive_all(Socket, []))
    after gen_tcp:close(Socket)
    end.

receive_all(Socket, Chunks) ->
    case gen_tcp:recv(Socket, 0, 2000) of
        {ok, Chunk} -> receive_all(Socket, [Chunk | Chunks]);
        {error, closed} -> iolist_to_binary(lists:reverse(Chunks));
        Error -> error({receive_failed, Error})
    end.

parse_response(Data) ->
    [Head, Body] = binary:split(Data, <<"\r\n\r\n">>),
    [StatusLine | Lines] = binary:split(Head, <<"\r\n">>, [global]),
    [_, Code | _] = binary:split(StatusLine, <<" ">>, [global]),
    Headers = maps:from_list([begin
        [Name, Value] = binary:split(Line, <<": ">>), {Name, Value}
    end || Line <- Lines]),
    {binary_to_integer(Code), Headers, Body}.
