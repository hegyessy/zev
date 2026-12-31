-module(zev_error_transport_tests).
-include_lib("eunit/include/eunit.hrl").

error_transport_test_() -> {timeout, 15, fun error_transport/0}.

error_transport() ->
    {ok, _} = application:ensure_all_started(zev_web),
    Owner = self(),
    Html = ~"<main>Safe error</main>",
    Error = fun(#{error := #{status := Status}}) ->
        Owner ! {error_callback, Status},
        zev_http:html(Status, Html)
    end,
    App = zev_web:compile([
        {get, ~"/ok", fun(_) -> zev_http:text(~"ok") end},
        {get, ~"/crash", fun(_) -> error(~"private payload") end},
        {post, ~"/echo", fun(#{request := #{body := Body}}) -> zev_http:text(Body) end}
    ], [], #{error_handler => Error}),
    Listener = {?MODULE, make_ref()},
    {ok, _} = zev_cowboy:start(Listener, App,
        #{port => 0, max_body_bytes => 8, body_timeout_ms => 150}),
    try
        {_, Port} = zev_cowboy:addr(Listener),
        {404, HeadHeaders, <<>>} = request(Port, ~"HEAD", ~"/missing", [], <<>>),
        ?assertEqual(integer_to_binary(byte_size(Html)), maps:get(~"content-length", HeadHeaders)),
        ?assertEqual(~"text/html; charset=utf-8", maps:get(~"content-type", HeadHeaders)),
        callback(404),
        {405, MethodHeaders, Html} = request(Port, ~"POST", ~"/ok", [], <<>>),
        ?assertEqual(~"GET, HEAD, OPTIONS", maps:get(~"allow", MethodHeaders)),
        callback(405),
        ?assertMatch({204, _, <<>>}, request(Port, ~"OPTIONS", ~"/ok", [], <<>>)),
        no_callback(),
        {500, FailureHeaders, Html} = request(Port, ~"GET", ~"/crash", [], <<>>),
        ?assert(is_binary(maps:get(~"x-zev-error-id", FailureHeaders))),
        ?assertEqual(~"nosniff", maps:get(~"x-content-type-options", FailureHeaders)),
        callback(500),
        {413, LargeHeaders, LargeBody} = request(Port, ~"POST", ~"/echo",
            [~"content-length: 9\r\n"], ~"123456789"),
        ?assertEqual(~"text/plain; charset=utf-8", maps:get(~"content-type", LargeHeaders)),
        ?assertNotEqual(Html, LargeBody),
        no_callback(),
        {408, TimeoutHeaders, TimeoutBody} = request(Port, ~"POST", ~"/echo",
            [~"content-length: 3\r\n"], <<>>),
        ?assertEqual(~"text/plain; charset=utf-8", maps:get(~"content-type", TimeoutHeaders)),
        ?assertNotEqual(Html, TimeoutBody),
        no_callback()
    after zev_cowboy:stop(Listener) end.

callback(Status) ->
    receive {error_callback, Status} -> ok after 1000 -> error(missing_error_callback) end,
    no_callback().

no_callback() ->
    receive {error_callback, _} -> error(unexpected_error_callback) after 0 -> ok end.

request(Port, Method, Path, Headers, Body) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 1000),
    try
        ok = gen_tcp:send(Socket, [Method, ~" ", Path,
            ~" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n", Headers, ~"\r\n", Body]),
        parse(receive_all(Socket, []))
    after gen_tcp:close(Socket) end.

receive_all(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 3000) of
        {ok, Data} -> receive_all(Socket, [Data | Acc]);
        {error, closed} -> iolist_to_binary(lists:reverse(Acc));
        Error -> error({response_read_failed, Error})
    end.

parse(Raw) ->
    [Head, Body] = binary:split(Raw, ~"\r\n\r\n"),
    [StatusLine | HeaderLines] = binary:split(Head, ~"\r\n", [global]),
    [_, Status | _] = binary:split(StatusLine, ~" ", [global]),
    Headers = maps:from_list([begin
        [Name, Value] = binary:split(Line, ~":"),
        {string:lowercase(Name), string:trim(Value)}
    end || Line <- HeaderLines]),
    {binary_to_integer(Status), Headers, Body}.
