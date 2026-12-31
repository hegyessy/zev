-module(zev_development_origin_tests).
-include_lib("eunit/include/eunit.hrl").
-export([config/0, routes/0]).

config() ->
    put(config_calls, case get(config_calls) of undefined -> 1; N -> N + 1 end),
    #{views => false, static => false, request_log => false, startup_log => false,
        sessions => #{origin => development, namespace => ~"local_origin"}}.
routes() -> zev_test_client_app:routes().

inspection_and_compile_boundary_test() -> isolated(fun() ->
    erase(config_calls),
    ?assertMatch(#{sessions := #{origin := development, development_http := true}}, zev:config(?MODULE)),
    ?assertEqual(1, get(config_calls)),
    ?assert(lists:member(#{method => ~"GET", path => ~"/preferences"}, zev:routes(?MODULE))),
    ?assertError({invalid_option, sessions, origin, concrete_origin_required}, zev:compile(?MODULE)),
    application:set_env(zev, development_server, true),
    ?assertError({invalid_option, sessions, origin, concrete_origin_required}, zev:compile(?MODULE)),
    ?assertError({invalid_option, sessions, same_site, none_requires_https},
        zev:config(?MODULE, #{sessions => #{origin => development, same_site => none}})),
    ?assertError({invalid_option, sessions, origin, https_required},
        zev:config(?MODULE, #{sessions => #{origin => development, development_http => false}}))
end).

explicit_origin_precedence_test() -> isolated(fun() ->
    os:putenv("APP_ORIGIN", "https://public.example"),
    ?assertMatch(#{sessions := #{origin := ~"https://public.example", development_http := false}},
        zev:config(?MODULE)),
    ?assertError({invalid_option, sessions, origin, development_requires_loopback_http},
        zev:config(?MODULE, #{sessions => #{origin => development, development_http => true}})),
    os:putenv("APP_ORIGIN", "http://localhost:4000"),
    ?assertMatch(#{sessions := #{origin := ~"http://localhost:4000", development_http := true}},
        zev:config(?MODULE)),
    ?assertError({invalid_option, sessions, origin, https_required},
        zev:config(?MODULE, #{sessions => #{origin => development, development_http => false}})),
    os:putenv("APP_ORIGIN", "http://public.example"),
    ?assertError({invalid_option, sessions, origin, development_requires_loopback_http}, zev:config(?MODULE)),
    os:putenv("APP_ORIGIN", ""),
    ?assertError({invalid_option, sessions, origin, expected_origin_without_path}, zev:config(?MODULE)),
    %% An ordinary origin never consults APP_ORIGIN and keeps session defaults.
    ?assertMatch(#{sessions := #{origin := ~"https://fixed.example"}},
        zev:config(?MODULE, #{sessions => #{origin => ~"https://fixed.example"}})),
    ?assertError({invalid_option, sessions, origin, https_required},
        zev:config(?MODULE, #{sessions => #{origin => ~"http://localhost:4000"}}))
end).

startup_authorization_and_bind_test() -> isolated(fun() ->
    ?assertError({invalid_option, sessions, origin, development_server_required},
        zev_config:prepare_start(?MODULE, #{})),
    application:set_env(zev, development_server, true),
    [?assertError({invalid_option, sessions, origin, development_requires_loopback_listener},
        zev_config:prepare_start(?MODULE, #{ip => Ip})) ||
        Ip <- [{0, 0, 0, 0}, {192, 0, 2, 1}, {0, 0, 0, 0, 0, 0, 0, 0}]],
    [?assertMatch({#{ip := Ip}, _}, zev_config:prepare_start(?MODULE, #{ip => Ip})) ||
        Ip <- [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]],
    application:unset_env(zev, development_server),
    os:putenv("APP_ORIGIN", "https://public.example"),
    ?assertMatch({#{sessions := #{origin := ~"https://public.example"}}, _},
        zev_config:prepare_start(?MODULE, #{ip => {0, 0, 0, 0}}))
end).

isolated_test_client_test() -> isolated(fun() ->
    zev_test:with_app(?MODULE, #{}, fun(Client) ->
        {First, WithCookie} = zev_test:get(Client, ~"/preferences"),
        ?assertMatch(#{cookies := #{~"zev_dev_local_origin" := {_, #{secure := false}}}}, First),
        {Saved, _} = zev_test:submit(WithCookie, zev_test:form(First, ~"/preferences"), #{~"name" => ~"Ada"}),
        ?assertMatch(#{status := 303}, Saved),
        ?assertEqual(false, os:getenv("APP_ORIGIN")),
        ?assertEqual(undefined, application:get_env(zev, development_server))
    end),
    {ok, Store} = zev_session_memory:start_link(#{}),
    try
        zev_test:with_app(?MODULE,
            #{sessions => #{origin => development, store => {zev_session_memory, Store}}},
            fun(Client) -> ?assertMatch({#{status := 200}, _}, zev_test:get(Client, ~"/preferences")) end),
        ?assert(is_process_alive(Store))
    after gen_server:stop(Store) end,
    os:putenv("APP_ORIGIN", "https://public.example"),
    zev_test:with_app(?MODULE, #{}, fun(Client) ->
        {Response, _} = zev_test:get(Client, ~"/preferences"),
        ?assertMatch(#{cookies := #{~"__Host-zev_local_origin" := {_, #{secure := true}}}}, Response)
    end)
end).

bound_listener_and_reload_test() -> isolated(fun() ->
    application:set_env(zev, development_server, true),
    {ok, _} = zev:start(?MODULE, #{port => 0}),
    Port = zev:port(?MODULE),
    Origin = iolist_to_binary([~"http://127.0.0.1:", integer_to_binary(Port)]),
    try
        {200, Headers, Body} = request(Port, ~"GET", [], <<>>),
        Cookie = hd(binary:split(maps:get(~"set-cookie", Headers), ~";")),
        #{fields := Fields} = zev_test:form(#{body => Body}, ~"/preferences"),
        Data = uri_string:compose_query(maps:to_list(Fields#{~"name" => ~"Ada"})),
        ?assertMatch({303, _, _}, post(Port, Cookie, Origin, Data)),
        ?assertMatch({403, _, _}, post(Port, Cookie, ~"http://hostile.example", Data)),
        ?assertMatch({403, _, _}, post(Port, Cookie, ~"http://127.0.0.1:8080", Data)),
        ok = zev:reload_resources(?MODULE),
        ?assertEqual(Port, zev:port(?MODULE)),
        ?assertMatch({303, _, _}, post(Port, Cookie, Origin, Data))
    after zev:stop(?MODULE) end,
    %% Code reload restarts the site on the port retained by the CLI.
    {ok, _} = zev:start(?MODULE, #{port => Port}),
    try
        {200, Headers2, Body2} = request(Port, ~"GET", [], <<>>),
        Cookie2 = hd(binary:split(maps:get(~"set-cookie", Headers2), ~";")),
        #{fields := Fields2} = zev_test:form(#{body => Body2}, ~"/preferences"),
        ?assertMatch({303, _, _}, post(Port, Cookie2, Origin,
            uri_string:compose_query(maps:to_list(Fields2#{~"name" => ~"Grace"}))))
    after zev:stop(?MODULE) end
end).

ipv6_listener_origin_test() -> isolated(fun() ->
    application:set_env(zev, development_server, true),
    Ip = {0, 0, 0, 0, 0, 0, 0, 1},
    {ok, _} = zev:start(?MODULE, #{ip => Ip, port => 0}),
    try
        Port = zev:port(?MODULE), Endpoint = {Ip, Port},
        {200, Headers, Body} = request(Endpoint, ~"GET", [], <<>>),
        Cookie = hd(binary:split(maps:get(~"set-cookie", Headers), ~";")),
        #{fields := Fields} = zev_test:form(#{body => Body}, ~"/preferences"),
        Data = uri_string:compose_query(maps:to_list(Fields#{~"name" => ~"Ada"})),
        Origin = iolist_to_binary([~"http://[::1]:", integer_to_binary(Port)]),
        ?assertMatch({303, _, _}, post(Endpoint, Cookie, Origin, Data)),
        IPv4Origin = iolist_to_binary([~"http://127.0.0.1:", integer_to_binary(Port)]),
        ?assertMatch({403, _, _}, post(Endpoint, Cookie, IPv4Origin, Data))
    after zev:stop(?MODULE) end
end).

explicit_https_listener_test() -> isolated(fun() ->
    os:putenv("APP_ORIGIN", "https://public.example"),
    {ok, _} = zev:start(?MODULE, #{port => 0}),
    try
        Port = zev:port(?MODULE),
        {200, Headers, Body} = request(Port, ~"GET", [], <<>>),
        SetCookie = maps:get(~"set-cookie", Headers),
        ?assertNotEqual(nomatch, binary:match(SetCookie, ~"; Secure")),
        Cookie = hd(binary:split(SetCookie, ~";")),
        #{fields := Fields} = zev_test:form(#{body => Body}, ~"/preferences"),
        Data = uri_string:compose_query(maps:to_list(Fields#{~"name" => ~"Ada"})),
        ?assertMatch({303, _, _}, post(Port, Cookie, ~"https://public.example", Data)),
        LocalOrigin = iolist_to_binary([~"http://127.0.0.1:", integer_to_binary(Port)]),
        ?assertMatch({403, _, _}, post(Port, Cookie, LocalOrigin, Data))
    after zev:stop(?MODULE) end
end).

isolated(Fun) ->
    {ok, _} = application:ensure_all_started(zev_csrf),
    Origin = os:getenv("APP_ORIGIN"), Port = os:getenv("PORT"),
    Development = application:get_env(zev, development_server),
    os:unsetenv("APP_ORIGIN"), os:unsetenv("PORT"),
    application:unset_env(zev, development_server),
    try Fun()
    after
        restore("APP_ORIGIN", Origin), restore("PORT", Port),
        case Development of
            undefined -> application:unset_env(zev, development_server);
            {ok, Value} -> application:set_env(zev, development_server, Value)
        end
    end.
restore(Name, false) -> os:unsetenv(Name);
restore(Name, Value) -> os:putenv(Name, Value).

post(Port, Cookie, Origin, Data) ->
    request(Port, ~"POST", [~"cookie: ", Cookie, ~"\r\norigin: ", Origin,
        ~"\r\ncontent-type: application/x-www-form-urlencoded\r\n"], Data).
request(Port, Method, Headers, Data) when is_integer(Port) ->
    request({{127, 0, 0, 1}, Port}, Method, Headers, Data);
request({Ip, Port}, Method, Headers, Data) ->
    Family = case tuple_size(Ip) of 4 -> inet; 8 -> inet6 end,
    {ok, Socket} = gen_tcp:connect(Ip, Port, [Family, binary, {active, false}], 2000),
    try
        ok = gen_tcp:send(Socket, [Method, ~" /preferences HTTP/1.1\r\nhost: hostile.example\r\n",
            ~"connection: close\r\n", Headers, ~"content-length: ",
            integer_to_binary(iolist_size(Data)), ~"\r\n\r\n", Data]),
        [Head, Body] = binary:split(receive_all(Socket, []), ~"\r\n\r\n"),
        [Status | Lines] = binary:split(Head, ~"\r\n", [global]),
        [_, Code | _] = binary:split(Status, ~" ", [global]),
        ResponseHeaders = maps:from_list([begin [K, V] = binary:split(Line, ~": "), {K, V} end || Line <- Lines]),
        {binary_to_integer(Code), ResponseHeaders, Body}
    after gen_tcp:close(Socket) end.
receive_all(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 2000) of
        {ok, Data} -> receive_all(Socket, [Data | Acc]);
        {error, closed} -> iolist_to_binary(lists:reverse(Acc))
    end.
