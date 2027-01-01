-module(zev_cowboy_tests).
-export([init/2, websocket_handle/2, websocket_info/2]).
-include_lib("eunit/include/eunit.hrl").
-export([log/2]).

http_test_() ->
    {setup, fun setup/0, fun cleanup/1, fun({_, Port}) -> [
        ?_test(get_and_head(Port)),
        ?_test(methods(Port)),
        ?_test(authentication(Port)),
        ?_test(websocket(Port)),
        ?_test(path_security(Port)),
        ?_test(body_limits(Port)),
        ?_test(crash_isolation(Port))
    ] end}.

body_deadline_test_() ->
    %% Only the deliberately incomplete request needs a short body deadline.
    {setup, fun() -> setup(zev_http_deadline_test, #{body_timeout_ms => 150}) end,
        fun cleanup/1, fun({_, Port}) -> ?_test(body_deadline(Port)) end}.

early_error_headers_test_() ->
    [{setup, fun() -> setup(zev_early_test, #{body_timeout_ms => 150,
                                             early_error_headers => Callback}) end,
      fun cleanup/1, fun({_, Port}) -> ?_test(begin
          body_limits(Port),
          body_deadline(Port)
      end) end}
     || Callback <- [fun(_) -> error(callback_failed) end, fun(_) -> invalid end,
                     fun(_) -> #{~"content-length" => ~"1234"} end]].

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

%% `early_error_headers` is application code on a path with no diagnostics
%% boundary. Whatever it does, the client still gets the 413 or 408 with the
%% framework's own headers, and the operator gets one report that names the
%% callback and nothing from the request.
early_error_headers_failure_test_() ->
    [{atom_to_list(Class), {setup,
        fun() -> setup({zev_http_early_error, Class},
            #{body_timeout_ms => 150, early_error_headers => Callback}) end,
        fun cleanup/1,
        fun({_, Port}) -> ?_test(early_error_headers_failure(Port, Class)) end}}
     || {Class, Callback} <- [
        {error, fun(#{~"x-secret" := Secret}) -> error({lookup_failed, Secret}) end},
        {throw, fun(#{~"x-secret" := Secret}) -> throw(Secret) end},
        {exit, fun(#{~"x-secret" := Secret}) -> exit(Secret) end},
        {bad_return, fun(#{~"x-secret" := Secret}) -> [{~"x-echo", Secret}] end},
        {bad_return, fun(#{~"x-secret" := Secret}) -> #{~"x-echo" => binary_to_list(Secret)} end},
        {bad_return, fun(#{~"x-secret" := Secret}) -> #{~"content-length" => Secret} end}]].

early_error_headers_failure(Port, Class) ->
    Secret = ~"early-error-secret-4f1c",
    lists:foreach(fun({Status, Body, Headers, Sent}) ->
        {Response, Events} = logged(fun() ->
            request(Port, ~"POST", ~"/echo", [~"x-secret: ", Secret, ~"\r\n" | Headers], Sent)
        end),
        {Status, ResponseHeaders, Body} = Response,
        ?assertEqual(~"nosniff", maps:get(~"x-content-type-options", ResponseHeaders)),
        ?assertEqual(~"text/plain; charset=utf-8", maps:get(~"content-type", ResponseHeaders)),
        ?assertNot(maps:is_key(~"x-echo", ResponseHeaders)),
        [#{level := error, msg := {report, Report},
           meta := #{zev_component := listener, report_cb := Format}} = Event] = Events,
        ?assertEqual(#{event => zev_cowboy_callback_failed,
            callback => early_error_headers, class => Class}, Report),
        {Text, Args} = Format(Report),
        Line = unicode:characters_to_binary(io_lib:format(Text, Args)),
        ?assertNotEqual(nomatch, binary:match(Line, ~"early_error_headers")),
        Said = case Class of
            bad_return -> ~"did not return a map";
            _ -> <<"raised (", (atom_to_binary(Class))/binary, ")">>
        end,
        ?assertNotEqual(nomatch, binary:match(Line, Said)),
        Logged = unicode:characters_to_binary(io_lib:format("~0tp ~ts", [Event, Line])),
        [?assertEqual({Private, nomatch}, {Private, binary:match(Logged, Private)}) ||
            Private <- [Secret, ~"lookup_failed", ~"/echo", ~"123456789"]]
    end, [{413, ~"Payload Too Large", [~"content-length: 9\r\n"], ~"123456789"},
          {408, ~"Request Timeout", [~"content-length: 8\r\n"], ~"1"}]),
    %% The listener still serves, and a request that fits never runs the callback.
    ?assertMatch({{200, _, ~"12345678"}, []}, logged(fun() ->
        request(Port, ~"POST", ~"/echo", [~"content-length: 8\r\n"], ~"12345678")
    end)).

early_error_headers_success_test_() ->
    {setup,
        fun() -> setup(zev_http_early_error_ok, #{early_error_headers =>
            fun(#{~"x-tenant" := Tenant}) -> #{~"x-tenant" => Tenant, ~"vary" => ~"X-Tenant"} end}) end,
        fun cleanup/1,
        fun({_, Port}) -> ?_test(begin
            {{413, Headers, ~"Payload Too Large"}, Events} = logged(fun() ->
                request(Port, ~"POST", ~"/echo",
                    [~"x-tenant: blue\r\n", ~"content-length: 9\r\n"], ~"123456789")
            end),
            ?assertMatch(#{~"x-tenant" := ~"blue", ~"vary" := ~"X-Tenant",
                ~"x-content-type-options" := ~"nosniff"}, Headers),
            ?assertEqual([], Events)
        end) end}.

%% Collect the listener's own log events while Fun runs. The request process
%% logs, so wait for the response before reading the mailbox.
logged(Fun) ->
    Console = case logger:get_handler_config(default) of
        {ok, #{level := Level}} -> Level;
        _ -> none
    end,
    _ = logger:set_handler_config(default, level, none),
    ok = logger:add_handler(?MODULE, ?MODULE, #{level => all, config => self()}),
    try Fun() of
        Result -> timer:sleep(50), {Result, logged()}
    after
        ok = logger:remove_handler(?MODULE),
        _ = logger:set_handler_config(default, level, Console)
    end.

logged() -> receive {log, Event} -> [Event | logged()] after 0 -> [] end.

log(Event, #{config := Owner}) -> Owner ! {log, Event}, ok.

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
    Decorate = fun(Ctx, Next) ->
        R = zev_http:header(~"x-upgrade", ~"ready", Next(Ctx)),
        zev_http:cookie(~"board", ~"ready", #{}, R)
    end,
    App = zev_web:compile([
        {get, ~"/forced", fun(_) ->
            #{status => 101, headers => #{}, body => <<>>, websocket => {?MODULE, authorized}}
        end},
        {get, ~"/socket", [Auth, Decorate], fun(Ctx) ->
            zev_cowboy:websocket(Ctx, ?MODULE, authorized)
        end},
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

init(Req, authorized) -> {cowboy_websocket, Req, ready}.
websocket_handle(_, State) -> {[], State}.
websocket_info(_, State) -> {[], State}.

websocket(Port) ->
    ?assertMatch({426, #{~"upgrade" := ~"websocket"}, _},
        request(Port, ~"GET", ~"/forced", [], <<>>)),
    Auth = ~"authorization: Bearer test\r\n",
    Key = ~"dGhlIHNhbXBsZSBub25jZQ==",
    ?assertMatch({401, _, _}, handshake(Port, <<>>, Key)),
    ?assertMatch({426, #{~"upgrade" := ~"websocket", ~"connection" := ~"upgrade",
                        ~"x-upgrade" := ~"ready", ~"set-cookie" := <<"board=ready", _/binary>>}, _},
        handshake(Port, Auth, ~"bad")),
    ?assertMatch({426, _, _}, handshake(Port, Auth, ~"!!!!!!!!!!!!!!!!!!!!!!!!")),
    {101, Headers, _} = handshake(Port, Auth, Key),
    ?assertEqual(~"ready", maps:get(~"x-upgrade", Headers)),
    ?assertMatch(<<"board=ready", _/binary>>, maps:get(~"set-cookie", Headers)),
    ?assertEqual(~"s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", maps:get(~"sec-websocket-accept", Headers)).

handshake(Port, Auth, Key) ->
    {ok, Socket} = gen_tcp:connect({127,0,0,1}, Port, [binary, {active, false}], 2000),
    try
        ok = gen_tcp:send(Socket, [
            ~"GET /socket HTTP/1.1\r\nhost: localhost\r\nconnection: Upgrade\r\n",
            ~"upgrade: websocket\r\nsec-websocket-version: 13\r\nsec-websocket-key: ",
            Key, ~"\r\n", Auth, ~"\r\n"]),
        receive_head(Socket, <<>>)
    after gen_tcp:close(Socket) end.

receive_head(Socket, Acc) ->
    {ok, Data} = gen_tcp:recv(Socket, 0, 2000),
    Bin = <<Acc/binary, Data/binary>>,
    case binary:match(Bin, ~"\r\n\r\n") of
        nomatch -> receive_head(Socket, Bin);
        _ -> parse_response(Bin)
    end.

json_deadline_test_() ->
    {setup, fun() -> setup(zev_json_deadline, #{body_timeout_ms => 150, early_errors => json}) end,
        fun cleanup/1, fun({_, Port}) -> ?_test(begin
            {408, _, Body} = request(Port, ~"POST", ~"/echo", [~"content-length: 8\r\n"], ~"1"),
            ?assertEqual(#{~"error" => ~"request_timeout"}, json:decode(Body))
        end) end}.

listener_options_test() ->
    App = zev_web:compile([]),
    Spec = fun(Options) -> zev_cowboy:child_spec(test_options, App, Options) end,
    ?assertError({invalid_option, cowboy, options, expected_map}, Spec([])),
    ?assertError({invalid_option, cowboy, options, {unknown_keys, [typo]}}, Spec(#{typo => 1})),
    lists:foreach(fun({Key, Bad}) ->
        ?assertError({invalid_option, cowboy, Key, _}, Spec(#{Key => Bad})),
        ?assertError({invalid_option, cowboy, Key, _},
            zev_cowboy:start(test_options, App, #{Key => Bad}))
    end, [{port, 65536}, {port, -1}, {ip, {127, 0, 0, 256}}, {max_body_bytes, -1},
          {early_error_headers, fun() -> #{} end}, {early_errors, html},
          {max_connections, infinity}, {body_timeout_ms, 0}, {idle_timeout_ms, 1.5},
          {num_acceptors, 0}, {request_timeout_ms, 0}]),
    #{start := {_, _, [_, _, Transport, _, Protocol]}} =
        Spec(#{port => 0, max_body_bytes => 0, num_acceptors => 3, request_timeout_ms => 1200}),
    ?assertMatch(#{num_acceptors := 3}, Transport),
    ?assertMatch(#{request_timeout := 1200, env := #{max_body_bytes := 0}}, Protocol).
