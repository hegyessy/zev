-module(zev_surrealdb_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("public_key/include/public_key.hrl").

options() ->
    #{url => ~"https://localhost", namespace => ~"zev", database => ~"docs",
      table => ~"drafts", username => ~"writer", password => ~"writer-only"}.

configuration_test() ->
    Opts = options(),
    [begin
        ?assertException(error, {invalid_option, surrealdb, _, _},
            zev_surrealdb:new(maps:merge(Opts, Bad)))
    end || Bad <- [#{url => ~"http://127.0.0.1:8000"},
        #{url => ~"http://localhost:8000", development_http => true},
        #{url => ~"http://127.0.0.1.evil:80", development_http => true},
        #{url => ~"https://user:secret@localhost"}, #{url => ~"https://localhost/db"},
        #{url => ~"https://localhost?test"}, #{url => ~"https://localhost#test"},
        #{namespace => ~"bad\r\nHeader: value"}, #{database => <<>>}, #{table => ~"bad;"},
        #{username => ~"anon:user"}, #{password => <<>>}, #{timeout => 0},
        #{max_body => -1}, #{cacerts => [<<>> | improper]}, #{unexpected => true}]],
    Client = zev_surrealdb:new(Opts),
    Printed = iolist_to_binary(io_lib:format("~p", [Client])),
    ?assertEqual(nomatch, binary:match(Printed, [~"writer-only", base64:encode(~"writer:writer-only")])).

invalid_arguments_test() ->
    Client = zev_surrealdb:new((options())#{max_body => 1}),
    Id = ~"note",
    [?assertEqual({error, invalid}, zev_surrealdb:get(Client, Invalid)) ||
        Invalid <- [<<>>, <<255>>, invalid, binary:copy(~"a", 513)]],
    [?assertEqual({error, invalid}, zev_surrealdb:create(Client, Id, Invalid)) ||
        Invalid <- [[], #{atom => true}, #{Id => atom}, #{Id => <<255>>},
            #{Id => [1 | improper]}, #{Id => 9007199254740992}]],
    ?assertEqual({error, invalid}, zev_surrealdb:replace(Client, Id, <<>>, #{})),
    ?assertEqual({error, invalid}, zev_surrealdb:delete(Client, Id, ~"stale")),
    ?assertEqual({error, too_large}, zev_surrealdb:create(Client, Id, #{})).

%% Generate a new test-only CA and localhost identity each time.
tls_test() ->
    {ok, _} = application:ensure_all_started(ssl),
    Alt = #'Extension'{extnID = ?'id-ce-subjectAltName', critical = false,
        extnValue = [{dNSName, "localhost"}]},
    Key = {key, {namedCurve, secp256r1}},
    Cert = public_key:pkix_test_data(#{root => [Key, {digest, sha256}], intermediates => [],
        peer => [Key, {digest, sha256}, {extensions, [Alt]}]}),
    {ok, Listener} = ssl:listen(0, [binary, {active, false}, {ip, {127,0,0,1}} | Cert]),
    {ok, {_, Port}} = ssl:sockname(Listener),
    URL = iolist_to_binary(["https://localhost:", integer_to_list(Port)]),
    Client = zev_surrealdb:new((options())#{url => URL, cacerts => proplists:get_value(cacerts, Cert)}),
    Parent = self(),
    Worker = spawn_link(fun() ->
        {ok, S} = ssl:transport_accept(Listener, 2000),
        {ok, Socket} = ssl:handshake(S, 2000),
        {ok, Request} = ssl:recv(Socket, 0, 2000),
        Parent ! {self(), Request},
        ok = ssl:send(Socket, reply(#{id => 1, result => [#{status => ~"OK", result => []}]})),
        ssl:close(Socket)
    end),
    Id = ~"a'; DELETE drafts; --",
    try
        ?assertEqual(not_found, zev_surrealdb:get(Client, Id)),
        receive {Worker, Bytes} ->
            [Head, Body] = binary:split(Bytes, ~"\r\n\r\n"),
            ?assertMatch(<<"POST /rpc HTTP/1.1", _/binary>>, Head),
            ?assertNotEqual(nomatch, binary:match(Head, ~"Surreal-NS: zev\r\nSurreal-DB: docs")),
            ?assertNotEqual(nomatch, binary:match(Head, ~"Surreal-Auth-NS: zev\r\nSurreal-Auth-DB: docs")),
            #{~"params" := [Query, #{~"key" := Id, ~"tb" := ~"drafts"}]} = json:decode(Body),
            ?assertEqual(nomatch, binary:match(Query, Id))
        after 1000 -> error(timeout) end
    after ssl:close(Listener) end.

reply(JSON) ->
    Body = json:encode(JSON),
    [~"HTTP/1.1 200 OK\r\nContent-Length: ", integer_to_binary(iolist_size(Body)),
        ~"\r\n\r\n", Body].

unavailable_test() ->
    [unavailable(Response) || Response <- [
        <<>>,
        ~"HTTP/1.1 302 Moved\r\nLocation: https://example.invalid/\r\n\r\n",
        ~"HTTP/1.1 200 OK\r\nContent-Length: 4097\r\n\r\n",
        ~"HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\n{",
        reply(#{id => 1, error => #{message => ~"sensitive"}}),
        reply(#{id => 1, result => [#{status => ~"ERR", result => ~"private"}]}),
        reply(#{id => 2, result => [#{status => ~"OK", result => []}]}),
        reply(#{id => 1, result => [#{status => ~"OK", result => [#{}]}]})]].

%% A lost response must never trigger another write.
unavailable(Response) ->
    {ok, L} = gen_tcp:listen(0, [binary, {active, false}, {ip, {127,0,0,1}}]),
    {ok, Port} = inet:port(L),
    spawn_link(fun() ->
        {ok, S} = gen_tcp:accept(L, 2000),
        {ok, _} = gen_tcp:recv(S, 0, 2000),
        ok = gen_tcp:send(S, Response),
        gen_tcp:close(S)
    end),
    try
        Client = zev_surrealdb:new(local(Port)),
        ?assertEqual({error, unavailable}, zev_surrealdb:create(Client, ~"draft", #{})),
        ?assertEqual({error, timeout}, gen_tcp:accept(L, 5))
    after gen_tcp:close(L) end.

local(Port) ->
    URL = iolist_to_binary(["http://127.0.0.1:", integer_to_list(Port)]),
    (options())#{url => URL, development_http => true, max_body => 4096, timeout => 1000}.

%% Explicit opt-in. Use a fresh in-memory server with the table in the guide.
surrealdb_test_() ->
    case os:getenv("ZEV_TEST_SURREALDB_PORT") of
        false -> [];
        Value -> {timeout, 120, fun() -> lifecycle(list_to_integer(Value)) end}
    end.

lifecycle(Port) ->
    Client = zev_surrealdb:new(live_options(Port)),
    Id = <<(binary:encode_hex(crypto:strong_rand_bytes(16)))/binary, "'; DELETE drafts; --">>,
    Data = #{~"headline" => ~"Café", ~"content" => [null, true, -5, 1.25, #{~"quote" => ~"$tb"}]},
    ?assertEqual(not_found, zev_surrealdb:get(Client, Id)),
    {ok, #{revision := Rev, data := Data}} = zev_surrealdb:create(Client, Id, Data),
    ?assertEqual({error, conflict}, zev_surrealdb:create(Client, Id, #{})),
    ?assertEqual({ok, #{data => Data, revision => Rev}}, zev_surrealdb:get(Client, Id)),
    Bad = zev_surrealdb:new((live_options(Port))#{password => ~"incorrect"}),
    ?assertEqual({error, unavailable}, zev_surrealdb:get(Bad, Id)),
    {ok, #{revision := Next}} = Winner = race(fun(N) ->
        zev_surrealdb:replace(Client, Id, Rev, #{~"winner" => N})
    end),
    ?assertNotEqual(Rev, Next),
    ?assertEqual(Winner, zev_surrealdb:get(Client, Id)),
    ?assertEqual({error, conflict}, zev_surrealdb:delete(Client, Id, Rev)),
    ?assertEqual(ok, zev_surrealdb:delete(Client, Id, Next)),
    ?assertEqual(not_found, zev_surrealdb:get(Client, Id)),
    ?assertEqual({error, conflict}, zev_surrealdb:replace(Client, Id, Next, Data)),
    {ok, #{revision := Fresh}} = race(fun(_) -> zev_surrealdb:create(Client, Id, Data) end),
    ?assertNotEqual(Rev, Fresh),
    ?assertEqual({error, conflict}, zev_surrealdb:delete(Client, Id, Rev)),
    ?assertEqual(ok, zev_surrealdb:delete(Client, Id, Fresh)).

live_options(Port) -> (local(Port))#{timeout => 20000}.

race(Write) ->
    Parent = self(), Ref = make_ref(),
    [spawn_link(fun() -> Parent ! {Ref, Write(N)} end) || N <- lists:seq(1, 20)],
    Results = [receive {Ref, Reply} -> Reply after 30000 -> error(timeout) end ||
        _ <- lists:seq(1, 20)],
    [Winner] = [R || R <- Results, R =/= {error, conflict}],
    Winner.
