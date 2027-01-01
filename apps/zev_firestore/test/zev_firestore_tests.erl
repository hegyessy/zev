%% Offline: every request goes to a scripted listener on 127.0.0.1 through the
%% emulator endpoint. Nothing here contacts Firestore or a real emulator.
-module(zev_firestore_tests).
-include_lib("eunit/include/eunit.hrl").

-define(REV, ~"2026-12-31T10:15:30.123456Z").
-define(NEXT, ~"2026-12-31T10:16:00.5Z").
-define(PATH, "/v1/projects/demo-zev/databases/(default)/documents/notes/").
-define(COMMIT, ~"POST /v1/projects/demo-zev/databases/(default)/documents:commit HTTP/1.1").

configuration_test() ->
    Secret = ~"ya29.private-token",
    Emulator = #{project => ~"demo-zev", collection => ~"notes", emulator_port => 8080},
    Production = #{project => ~"zev-prod-1", collection => ~"notes", token => fun() -> Secret end},
    ?assert(is_map(zev_firestore:new(Emulator))),
    Printed = iolist_to_binary(io_lib:format("~p", [zev_firestore:new(Production)])),
    ?assertEqual(nomatch, binary:match(Printed, Secret)),
    lists:foreach(fun({Key, Reason, Config}) ->
        ?assertError({invalid_option, firestore, Key, Reason}, zev_firestore:new(Config))
    end, [
        {options, expected_map, []},
        {options, unknown_keys, Emulator#{host => ~"example.com"}},
        {project, required, maps:remove(project, Emulator)},
        {project, expected_project_id, Emulator#{project => ~"Demo_Zev"}},
        {project, expected_project_id, Emulator#{project => ~"demo-zev\n"}},
        {project, expected_demo_project, Emulator#{project => ~"zev-prod-1"}},
        {collection, required, maps:remove(collection, Emulator)},
        {collection, expected_collection_id, Emulator#{collection => ~"notes/drafts"}},
        {collection, expected_collection_id, Emulator#{collection => ~"__system__"}},
        {emulator_port, expected_port, Emulator#{emulator_port => 70000}},
        {emulator_port, {conflicts_with, token}, Emulator#{token => fun() -> Secret end}},
        {token, required, maps:remove(emulator_port, Emulator)},
        {token, expected_zero_arity_fun, Production#{token => Secret}},
        {timeout, expected_positive_integer, Emulator#{timeout => 0}},
        {max_body, expected_positive_integer, Emulator#{max_body => -1}}
    ]).

get_test() ->
    Stored = (fields())#{~"whole" => #{~"doubleValue" => 2},
                         ~"none" => #{~"arrayValue" => #{}},
                         ~"bare" => #{~"mapValue" => #{}}},
    with_server(fun(_) -> reply(200, doc(~"n1", Stored)) end, fun(Client) ->
        Expected = (data())#{~"whole" => 2.0, ~"none" => [], ~"bare" => #{}},
        ?assertEqual({ok, #{data => Expected, revision => ?REV}}, zev_firestore:get(Client, ~"n1")),
        {Line, Head, Body} = request(),
        ?assertEqual(<<"GET ", ?PATH, "n1 HTTP/1.1">>, Line),
        ?assertMatch({_, _}, binary:match(Head, ~"\r\nHost: 127.0.0.1:")),
        ?assertMatch({_, _}, binary:match(Head, ~"\r\nAuthorization: Bearer owner\r\n")),
        ?assertEqual(<<>>, Body)
    end),
    with_server(fun(_) -> reply(200, maps:remove(~"fields", doc(~"n1", #{}))) end, fun(Client) ->
        ?assertEqual({ok, #{data => #{}, revision => ?REV}}, zev_firestore:get(Client, ~"n1"))
    end),
    with_server(fun(_) -> failure(404, ~"NOT_FOUND") end, fun(Client) ->
        ?assertEqual(not_found, zev_firestore:get(Client, ~"n1"))
    end).

%% An ID is percent-encoded into the path, so it cannot add a segment or a query.
quoted_id_test() ->
    with_server(fun(_) -> reply(200, doc(~"a b?c=d", #{})) end, fun(Client) ->
        ?assertEqual({ok, #{data => #{}, revision => ?REV}}, zev_firestore:get(Client, ~"a b?c=d")),
        {Line, _, _} = request(),
        ?assertEqual(<<"GET ", ?PATH, "a%20b%3Fc%3Dd HTTP/1.1">>, Line)
    end).

create_test() ->
    with_server(fun(_) -> committed(#{updateTime => ?REV}) end, fun(Client) ->
        ?assertEqual({ok, #{data => data(), revision => ?REV}},
                     zev_firestore:create(Client, ~"a b", data())),
        assert_write(#{~"update" => update(~"a b"),
                       ~"currentDocument" => #{~"exists" => false}})
    end).

replace_test() ->
    with_server(fun(_) -> committed(#{updateTime => ?NEXT}) end, fun(Client) ->
        ?assertEqual({ok, #{data => data(), revision => ?NEXT}},
                     zev_firestore:replace(Client, ~"n1", ?REV, data())),
        assert_write(#{~"update" => update(~"n1"),
                       ~"currentDocument" => #{~"updateTime" => ?REV}})
    end).

delete_test() ->
    with_server(fun(_) -> committed(#{}) end, fun(Client) ->
        ?assertEqual(ok, zev_firestore:delete(Client, ~"n1", ?REV)),
        assert_write(#{~"delete" => maps:get(~"name", update(~"n1")),
                       ~"currentDocument" => #{~"updateTime" => ?REV}})
    end).

update(Id) -> maps:with([~"name", ~"fields"], doc(Id, fields())).

committed(Result) -> reply(200, #{writeResults => [Result], commitTime => ?NEXT}).

assert_write(Write) ->
    {Line, _, Body} = request(),
    ?assertEqual(?COMMIT, Line),
    ?assertEqual(#{~"writes" => [Write]}, json:decode(Body)).

uncertain_write_test() ->
    lists:foreach(fun(Response) ->
        with_server(fun(_) -> Response end, fun(Client) ->
            ?assertEqual({error, invalid_response}, zev_firestore:create(Client, ~"n1", #{})),
            _ = request(),
            no_request()
        end)
    end, [<<>>, reply(200, #{}), committed(#{}), committed(#{updateTime => ~"today"})]).

%% Each failure is reported once, as an atom, after exactly one request.
failures_test() ->
    Calls = #{get => fun(Client) -> zev_firestore:get(Client, ~"n1") end,
              create => fun(Client) -> zev_firestore:create(Client, ~"n1", data()) end,
              replace => fun(Client) -> zev_firestore:replace(Client, ~"n1", ?REV, data()) end,
              delete => fun(Client) -> zev_firestore:delete(Client, ~"n1", ?REV) end},
    lists:foreach(fun({Status, Code, Op, Expected}) ->
        with_server(fun(_) -> failure(Status, Code) end, fun(Client) ->
            ?assertEqual({error, Expected}, (maps:get(Op, Calls))(Client)),
            _ = request(),
            no_request()
        end)
    end, [
        {409, ~"ALREADY_EXISTS", create, conflict},
        {400, ~"FAILED_PRECONDITION", replace, conflict},
        {400, ~"FAILED_PRECONDITION", delete, conflict},
        {404, ~"NOT_FOUND", replace, conflict},
        {404, ~"NOT_FOUND", delete, conflict},
        {404, ~"NOT_FOUND", create, not_found},
        {400, ~"INVALID_ARGUMENT", create, invalid},
        {400, ~"FAILED_PRECONDITION", get, invalid},
        {401, ~"UNAUTHENTICATED", get, unauthorized},
        {403, ~"PERMISSION_DENIED", replace, forbidden},
        {409, ~"ABORTED", replace, busy},
        {429, ~"RESOURCE_EXHAUSTED", create, busy},
        {500, ~"INTERNAL", create, unavailable},
        {503, ~"UNAVAILABLE", delete, unavailable}
    ]).

transport_test() ->
    Document = iolist_to_binary(json:encode(doc(~"n1", fields()))),
    Found = {ok, #{data => data(), revision => ?REV}},
    check([~"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n",
           integer_to_binary(byte_size(Document), 16), ~"\r\n", Document, ~"\r\n0\r\n\r\n"], #{}, Found),
    check([~"HTTP/1.1 200 OK\r\n\r\n", Document], #{}, Found),
    check([~"HTTP/1.1 200 OK\r\n\r\n", Document], #{max_body => 64}, {error, response_too_large}),
    check(~"HTTP/1.1 200 OK\r\nContent-Length: 999999\r\n\r\n", #{max_body => 64},
          {error, response_too_large}),
    check(~"HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n{}", #{}, {error, invalid_response}),
    check(~"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nnot json!", #{}, {error, invalid_response}),
    check(~"HTTP/1.1 404 Missing\r\nContent-Length: 2\r\n\r\n{}", #{}, {error, unavailable}),
    check(~"HTTP/1.1 201 Created\r\nContent-Length: 2\r\n\r\n{}", #{}, {error, invalid_response}),
    check(~"HTTP/1.1 400 Bad\r\nContent-Length: 9\r\n\r\nnot json!", #{}, {error, invalid}),
    check(~"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/\r\nContent-Length: 0\r\n\r\n", #{},
          {error, unavailable}),
    check(<<>>, #{}, {error, invalid_response}).

response_test() ->
    Reply = fun(Document) -> reply(200, Document) end,
    Typed = fun(Value) -> Reply(doc(~"n1", #{~"field" => Value})) end,
    check(Reply(doc(~"other", #{})), #{}, {error, invalid_response}),
    check(Reply(maps:remove(~"updateTime", doc(~"n1", #{}))), #{}, {error, invalid_response}),
    check(Reply((doc(~"n1", #{}))#{~"updateTime" => ~"yesterday"}), #{}, {error, invalid_response}),
    check(Reply(doc(~"n1", [])), #{}, {error, invalid_response}),
    check(Typed(#{}), #{}, {error, invalid_response}),
    check(Typed(#{~"stringValue" => ~"a", ~"integerValue" => ~"1"}), #{}, {error, invalid_response}),
    check(Typed(#{~"integerValue" => ~"9223372036854775808"}), #{}, {error, invalid_response}),
    check(Typed(#{~"timestampValue" => ?REV}), #{}, {error, unsupported}),
    check(Typed(#{~"bytesValue" => ~"AAEC"}), #{}, {error, unsupported}),
    check(Typed(#{~"doubleValue" => ~"NaN"}), #{}, {error, unsupported}),
    check(Reply(doc(~"n1", #{~"__type__" => #{~"stringValue" => ~"__vector__"}})), #{},
          {error, unsupported}).

%% Rejected arguments never reach the network.
validation_test() ->
    with_server(fun(_) -> reply(200, doc(~"n1", #{})) end, #{max_body => 1024}, fun(Client) ->
        Deep = lists:foldl(fun(_, Inner) -> #{~"a" => Inner} end, 1, lists:seq(1, 25)),
        lists:foreach(fun(Id) ->
            ?assertEqual({error, invalid}, zev_firestore:get(Client, Id))
        end, [<<>>, ~".", ~"..", ~"a/b", ~"__id__", <<255>>, binary:copy(~"x", 1501), note, "note"]),
        lists:foreach(fun(Data) ->
            ?assertEqual({error, invalid}, zev_firestore:create(Client, ~"n1", Data)),
            ?assertEqual({error, invalid}, zev_firestore:replace(Client, ~"n1", ?REV, Data))
        end, [[], #{title => 1}, #{<<>> => 1}, #{~"__name__" => 1}, #{~"a" => atom},
              #{~"a" => <<255>>}, #{~"a" => 1 bsl 63}, #{~"a" => [[1]]}, #{~"a" => [1 | 2]},
              #{~"a" => {1, 2}}, Deep, #{~"a" => binary:copy(~"x", 1024)}]),
        lists:foreach(fun(Revision) ->
            ?assertEqual({error, invalid}, zev_firestore:replace(Client, ~"n1", Revision, #{})),
            ?assertEqual({error, invalid}, zev_firestore:delete(Client, ~"n1", Revision))
        end, [<<>>, ~"latest", ~"2026-12-31T10:15:30Z\n", ~"2026-12-31T10:15:30Z&x=1", undefined]),
        ?assertEqual({error, invalid}, zev_firestore:get(not_a_client, ~"n1")),
        no_request()
    end).

%% A token that cannot be used stops the call before any connection is opened.
token_test() ->
    Config = #{project => ~"zev-prod-1", collection => ~"notes"},
    lists:foreach(fun(Token) ->
        Client = zev_firestore:new(Config#{token => Token}),
        ?assertEqual({error, unauthorized}, zev_firestore:get(Client, ~"n1")),
        ?assertEqual({error, unauthorized}, zev_firestore:create(Client, ~"n1", #{}))
    end, [fun() -> error(~"ya29.private-token") end,
          fun() -> <<>> end,
          fun() -> undefined end,
          fun() -> ~"bad token\r\nInjected: yes" end,
          fun() -> binary:copy(~"x", 8193) end]).

deadline_test() ->
    Stall = fun(Socket) ->
        ok = gen_tcp:send(Socket, ~"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n"),
        timer:sleep(2000)
    end,
    with_server(fun(_) -> {stream, Stall} end, #{timeout => 120}, fun(Client) ->
        Start = erlang:monotonic_time(millisecond),
        ?assertEqual({error, unavailable}, zev_firestore:get(Client, ~"n1")),
        ?assert(erlang:monotonic_time(millisecond) - Start < 1000),
        _ = request(),
        no_request()
    end).

unreachable_test() ->
    {ok, Listener} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(Listener),
    ok = gen_tcp:close(Listener),
    Client = zev_firestore:new(#{project => ~"demo-zev", collection => ~"notes",
                                 emulator_port => Port, timeout => 500}),
    ?assertEqual({error, unavailable}, zev_firestore:create(Client, ~"n1", #{})).

%% Fixtures.

data() ->
    #{~"title" => ~"Smörgås", ~"count" => 3, ~"ratio" => 1.5, ~"done" => false, ~"due" => null,
      ~"tags" => [~"a", 1, #{~"deep" => [true]}], ~"meta" => #{~"nested" => #{}}}.

fields() ->
    #{~"title" => #{~"stringValue" => ~"Smörgås"},
      ~"count" => #{~"integerValue" => ~"3"},
      ~"ratio" => #{~"doubleValue" => 1.5},
      ~"done" => #{~"booleanValue" => false},
      ~"due" => #{~"nullValue" => null},
      ~"tags" => #{~"arrayValue" => #{~"values" => [
          #{~"stringValue" => ~"a"},
          #{~"integerValue" => ~"1"},
          #{~"mapValue" => #{~"fields" => #{~"deep" =>
              #{~"arrayValue" => #{~"values" => [#{~"booleanValue" => true}]}}}}}]}},
      ~"meta" => #{~"mapValue" => #{~"fields" =>
          #{~"nested" => #{~"mapValue" => #{~"fields" => #{}}}}}}}.

doc(Id, Fields) ->
    #{~"name" => <<"projects/demo-zev/databases/(default)/documents/notes/", Id/binary>>,
      ~"fields" => Fields, ~"createTime" => ?REV, ~"updateTime" => ?REV}.

reply(Status, JSON) ->
    Body = iolist_to_binary(json:encode(JSON)),
    [~"HTTP/1.1 ", integer_to_binary(Status), ~" Status\r\nContent-Type: application/json",
     ~"\r\nContent-Length: ", integer_to_binary(byte_size(Body)), ~"\r\nConnection: close\r\n\r\n", Body].

failure(Status, Code) ->
    reply(Status, #{~"error" => #{~"code" => Status, ~"status" => Code,
                                  ~"message" => ~"provider detail that must not surface"}}).

check(Response, Options, Expected) ->
    with_server(fun(_) -> Response end, Options, fun(Client) ->
        ?assertEqual(Expected, zev_firestore:get(Client, ~"n1")),
        _ = request(),
        no_request()
    end).

%% Scripted server. It reports each request to the test before answering, so a
%% replayed request is already in the mailbox when the call returns.

with_server(Handler, Fun) -> with_server(Handler, #{}, Fun).
with_server(Handler, Options, Fun) ->
    {ok, Listener} = gen_tcp:listen(0, [binary, {active, false}, {reuseaddr, true},
                                        {ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(Listener),
    Owner = self(),
    {Acceptor, Monitor} = spawn_monitor(fun() -> accept(Listener, Owner, Handler) end),
    Client = zev_firestore:new(maps:merge(#{project => ~"demo-zev", collection => ~"notes",
                                            emulator_port => Port}, Options)),
    try Fun(Client)
    after
        gen_tcp:close(Listener),
        exit(Acceptor, shutdown),
        receive {'DOWN', Monitor, process, Acceptor, _} -> ok end,
        flush()
    end.

accept(Listener, Owner, Handler) ->
    case gen_tcp:accept(Listener) of
        {ok, Socket} ->
            try serve(Socket, Owner, Handler) catch _:_ -> ok end,
            gen_tcp:close(Socket),
            accept(Listener, Owner, Handler);
        {error, _} -> ok
    end.

serve(Socket, Owner, Handler) ->
    Request = read_request(Socket, <<>>),
    Owner ! {request, Request},
    case Handler(Request) of
        {stream, Stream} -> Stream(Socket);
        Response -> gen_tcp:send(Socket, Response)
    end.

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
    {ok, Next} = gen_tcp:recv(Socket, 0, 2000),
    read_request(Socket, <<Buffer/binary, Next/binary>>).

request() ->
    receive {request, Request} ->
        [Head, Body] = binary:split(Request, ~"\r\n\r\n"),
        [Line | _] = binary:split(Head, ~"\r\n"),
        {Line, Head, Body}
    after 1000 -> error(no_request) end.

no_request() ->
    receive {request, _} -> error(unexpected_request) after 0 -> ok end.

flush() ->
    receive {request, _} -> flush() after 0 -> ok end.
