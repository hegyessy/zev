-module(zev_docs_flow_tests).
-include_lib("eunit/include/eunit.hrl").

browser_flow_test_() ->
    {setup, fun setup/0, fun cleanup/1, fun({Port, _}) -> [
        ?_test(guides(Port)),
        ?_test(health(Port)),
        ?_test(removed_demo_routes(Port))
    ] end}.

setup() ->
    Previous = os:getenv("PORT"),
    os:putenv("PORT", "0"),
    {ok, _} = application:ensure_all_started(zev_docs),
    {zev:port(zev_docs), Previous}.

cleanup({_, Previous}) ->
    ok = application:stop(zev_docs),
    case Previous of false -> os:unsetenv("PORT"); _ -> os:putenv("PORT", Previous) end.

guides(Port) ->
    {200, Headers, Home} = request(Port, <<"GET">>, <<"/">>, [], <<>>),
    contains(Home, <<"data-layout=\"docs\"">>),
    contains(Home, <<"href=\"/docs/local-examples\"">>),
    ?assertEqual(<<"no-store">>, maps:get(<<"cache-control">>, Headers)),
    {200, _, Guide} = request(Port, <<"GET">>, <<"/docs/local-examples">>, [], <<>>),
    contains(Guide, <<"Build your first app">>),
    contains(Guide, <<"/docs/records">>),
    ?assertMatch({200, _, _}, request(Port, <<"GET">>, <<"/static/built/tailwind.css">>, [], <<>>)).

health(Port) ->
    {200, _, <<"{\"status\":\"ok\"}">>} = request(Port, <<"GET">>, <<"/health">>, [], <<>>),
    ?assertMatch({200, _, <<>>}, request(Port, <<"HEAD">>, <<"/">>, [], <<>>)),
    ?assertMatch({405, _, _}, request(Port, <<"POST">>, <<"/health">>, [], <<>>)).

removed_demo_routes(Port) ->
    lists:foreach(fun(Path) ->
        ?assertMatch({404, _, _}, request(Port, <<"GET">>, Path, [], <<>>))
    end, [<<"/members">>, <<"/members/1">>, <<"/members/1/card">>, <<"/about">>, <<"/hello/Ada">>]).

contains(Body, Text) -> ?assertNotEqual(nomatch, binary:match(Body, Text)).

request(Port, Method, Path, Headers, Body) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 2000),
    try
        ok = gen_tcp:send(Socket, [Method, <<" ">>, Path,
            <<" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\ncontent-length: ">>,
            integer_to_binary(byte_size(Body)), <<"\r\n">>, Headers, <<"\r\n">>, Body]),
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
