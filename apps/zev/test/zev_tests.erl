-module(zev_tests).
-include_lib("eunit/include/eunit.hrl").

defaults_and_optional_callbacks_test() ->
    with_port(false, fun() ->
        Config = zev:config(zev_test_hello_app),
        ?assertMatch(#{port := 8080, ip := {127, 0, 0, 1}, middleware := [],
            views := #{engine := mustache, layout := false},
            static := #{prefix := <<"/static">>}}, Config),
        App = zev:compile(zev_test_hello_app),
        ?assertMatch(#{status := 200, body := <<"Hello from Erlang!">>},
            zev_web:handle(App, zev_web:request(get, <<"/">>)))
    end).

%% `rebar3 eunit --cover` loads an instrumented copy of the app module, so
%% `code:which/1` no longer answers with the file that locates `priv/`.
cover_compiled_app_module_test() ->
    Module = zev_test_cover_app,
    Beam = code:where_is_file(atom_to_list(Module) ++ ".beam"),
    Views = filename:join([filename:dirname(filename:absname(Beam)), "priv", "views"]),
    Started = cover:start(),
    try
        %% Under `--cover` the module is instrumented before this test runs.
        case code:which(Module) of
            cover_compiled -> ok;
            _ -> ?assertEqual({ok, Module}, cover:compile_beam(Module))
        end,
        ?assertEqual(cover_compiled, code:which(Module)),
        with_port(false, fun() ->
            ?assertMatch(#{views := #{directory := Views}}, zev:config(Module)),
            ?assertMatch(#{status := 200, body := <<"covered">>},
                zev_web:handle(zev:compile(Module), zev_web:request(get, <<"/">>)))
        end)
    after
        case Started of {ok, _} -> cover:stop(); _ -> ok end
    end.

configuration_precedence_test() ->
    with_port(false, fun() -> ?assertEqual(4040, maps:get(port, zev:config(zev_test_config_app))) end),
    with_port("5050", fun() ->
        ?assertEqual(5050, maps:get(port, zev:config(zev_test_config_app))),
        ?assertEqual(6060, maps:get(port, zev:config(zev_test_config_app, #{port => 6060})))
    end),
    with_port("not-a-port", fun() ->
        ?assertError({invalid_option, config, 'PORT', expected_integer}, zev:config(zev_test_hello_app)),
        ?assertEqual(0, maps:get(port, zev:config(zev_test_hello_app, #{port => 0})))
    end).

%% A platform may export PORT with nothing in it. That is not a port: it is
%% the variable not being set, so `config/0` or the default still applies.
blank_port_is_unset_test_() ->
    [?_test(with_port(Blank, fun() ->
        ?assertEqual(4040, maps:get(port, zev:config(zev_test_config_app))),
        ?assertEqual(8080, maps:get(port, zev:config(zev_test_hello_app))),
        ?assertEqual(6060, maps:get(port, zev:config(zev_test_hello_app, #{port => 6060})))
    end)) || Blank <- ["", " ", "\t", " \n", "\r\n"]].

padded_port_is_accepted_test_() ->
    [?_test(with_port(Padded, fun() ->
        ?assertEqual(5050, maps:get(port, zev:config(zev_test_config_app)))
    end)) || Padded <- [" 5050", "5050 ", "\t5050\n", " 5050\r\n"]].

%% PORT ranks above `config/0`, so a value that is not a port stops startup
%% even when the app declares one. Only an explicit override bypasses it.
malformed_port_test_() ->
    [?_test(with_port(Bad, fun() ->
        ?assertError({invalid_option, config, 'PORT', expected_integer}, zev:config(zev_test_hello_app)),
        ?assertError({invalid_option, config, 'PORT', expected_integer}, zev:config(zev_test_config_app)),
        ?assertEqual(6060, maps:get(port, zev:config(zev_test_config_app, #{port => 6060})))
    end)) || Bad <- ["not-a-port", "80 80", "8080x", "0x50", "8080.0", "eighty", " - "]] ++
    [?_test(with_port(" 70000 ", fun() ->
        ?assertError({invalid_option, config, port, {expected_integer_range, 0, 65535}},
            zev:config(zev_test_hello_app))
    end))].

handler_idle_configuration_test() ->
    ?assertEqual(15000, maps:get(idle_timeout_ms, zev:config(zev_test_hello_app))),
    ?assertEqual(23000, maps:get(idle_timeout_ms,
        zev:config(zev_test_hello_app, #{idle_timeout_ms => 23000}))),
    ?assertError({invalid_option, config, idle_timeout_ms, {expected_integer_range, 1, infinity}},
        zev:config(zev_test_hello_app, #{idle_timeout_ms => 0})).

partial_nested_overrides_test() ->
    Config = zev:config(zev_test_config_app, #{port => 0, views => #{layout => test_layout,
        engines => #{additional => {test_renderer, #{}}}}, static => #{max_bytes => 100}}),
    ?assertMatch(#{views := #{engine := mustache, layout := test_layout,
        engines := #{custom := _, additional := _}},
        static := #{prefix := <<"/assets">>, max_bytes := 100, directory := _}}, Config),
    Disabled = zev:config(zev_test_config_app, #{views => false, static => false}),
    ?assertMatch(#{views := false, static := false}, Disabled),
    Enabled = zev:config(zev_test_disabled_app, #{views => #{layout => false}, static => #{}}),
    ?assertMatch(#{views := #{directory := _, engine := mustache}, static := #{prefix := <<"/static">>}}, Enabled).

renderer_registration_replacement_test() ->
    Config = zev:config(zev_test_config_app, #{views => #{layout => test_layout,
        engines => #{custom => {replacement_renderer, #{shared => new}},
                     additional => {test_renderer, #{}}}}}),
    Views = maps:get(views, Config),
    ?assertEqual(#{custom => {replacement_renderer, #{shared => new}},
                   additional => {test_renderer, #{}},
                   untouched => {test_renderer, #{keep => true}}}, maps:get(engines, Views)),
    ?assertEqual(test_layout, maps:get(layout, Views)),
    ?assertEqual(mustache, maps:get(engine, Views)),
    ?assertEqual(<<"/assets">>, maps:get(prefix, maps:get(static, Config))).

binary_layout_configuration_test() ->
    Config = zev:config(zev_test_config_app, #{views => #{layout => ~"layouts/site"}}),
    ?assertMatch(#{views := #{engine := mustache, layout := ~"layouts/site"}}, Config),
    ?assertError({invalid_option, config, layout, expected_atom_binary_or_false},
        zev:config(zev_test_config_app, #{views => #{layout => "layouts/site"}})).

malformed_configuration_is_value_free_test() ->
    Secret = <<"secret-configuration-value">>,
    Cases = [{Secret, startup, options, expected_map},
        {#{middleware => [Secret]}, config, middleware, expected_middleware_list},
        {#{views => #{directory => #{secret => Secret}}}, views, directory, expected_path},
        {#{views => #{engines => #{custom => {Secret, #{}}}}},
            engines, custom, expected_renderer_registration},
        {#{static => Secret}, static, options, expected_map}],
    [try zev:config(zev_test_hello_app, Options) of _ -> error(expected_exception)
     catch error:Reason:Stack ->
        ?assertEqual({invalid_option, Scope, Key, Expected}, Reason),
        ?assertEqual(nomatch, binary:match(term_to_binary({Reason, Stack}), Secret))
     end || {Options, Scope, Key, Expected} <- Cases].

invalid_configuration_test() ->
    ?assertError({invalid_option, startup, options, {unknown_keys, [typo]}}, zev:config(zev_test_hello_app, #{typo => true})),
    ?assertError({invalid_option, views, options, {unknown_keys, [typo]}}, zev:config(zev_test_hello_app, #{views => #{typo => true}})),
    ?assertError({invalid_option, config, port, {expected_integer_range, 0, 65535}}, zev:config(zev_test_hello_app, #{port => -1})),
    ?assertError({invalid_option, config, ip, expected_ip_tuple}, zev:config(zev_test_hello_app, #{ip => localhost})),
    ?assertError({invalid_option, config, engines, expected_map}, zev:config(zev_test_hello_app, #{views => #{engines => []}})),
    [?assertError({invalid_option, config, static_prefix, expected_path_prefix},
        zev:config(zev_test_hello_app, #{static => #{prefix => Prefix}}))
        || Prefix <- [~"/", ~"/assets\n"]],
    ?assertError({invalid_option, config, cors, expected_map_or_false}, zev:config(zev_test_hello_app, #{cors => []})),
    ?assertError({invalid_option, cors, origins, expected_nonempty_origin_list},
        zev:config(zev_test_hello_app, #{cors => #{origins => [<<"*">>]}})),
    ?assertError({missing_callback, zev_http, routes, 0}, zev:config(zev_http)).

shared_cors_policy_test() ->
    Origin = <<"https://spa.test">>,
    Cors = #{origins => [Origin], credentials => true},
    App = zev:compile(zev_test_hello_app, #{cors => Cors}),
    Response = zev_web:handle(App, zev_web:request(get, <<"/">>,
        #{headers => #{<<"origin">> => Origin}})),
    ?assertMatch(#{status := 200, headers := #{
        <<"access-control-allow-origin">> := Origin,
        <<"access-control-allow-credentials">> := <<"true">>,
        <<"vary">> := <<"Origin">>}}, Response),
    {ok, _} = zev:start(zev_test_hello_app, #{port => 0, cors => Cors,
        max_body_bytes => 8, request_log => false}),
    try
        Port = zev:port(zev_test_hello_app),
        Allowed = request(Port, <<"POST">>, <<"/">>,
            [<<"origin: ">>, Origin, <<"\r\ncontent-length: 9\r\n">>], <<"123456789">>),
        ?assertMatch({413, #{<<"access-control-allow-origin">> := Origin,
            <<"access-control-allow-credentials">> := <<"true">>,
            <<"vary">> := <<"Origin">>}, _}, Allowed),
        Hostile = request(Port, <<"POST">>, <<"/">>,
            [<<"origin: https://evil.test\r\ncontent-length: 9\r\n">>], <<"123456789">>),
        ?assertMatch({413, #{<<"vary">> := <<"Origin">>}, _}, Hostile),
        {_, HostileHeaders, _} = Hostile,
        ?assertNot(maps:is_key(<<"access-control-allow-origin">>, HostileHeaders))
    after ok = zev:stop(zev_test_hello_app)
    end.

managed_lifecycle_test() ->
    {ok, Pid} = zev:start(zev_test_hello_app, #{port => 0}),
    Port = zev:port(zev_test_hello_app),
    try
        ?assert(Port > 0),
        ?assertMatch({200, _, <<"Hello from Erlang!">>}, request(Port, <<"GET">>, <<"/">>)),
        ?assertMatch({error, {already_started, Pid}}, zev:start(zev_test_hello_app, #{port => 0}))
    after ok = zev:stop(zev_test_hello_app)
    end,
    ?assertNot(is_process_alive(Pid)),
    ?assertMatch({error, econnrefused}, gen_tcp:connect({127, 0, 0, 1}, Port, [], 1000)),
    ?assertEqual({error, not_found}, zev:stop(zev_test_hello_app)),
    {ok, Again} = zev:start(zev_test_hello_app, #{port => 0}),
    ?assert(is_pid(Again)),
    ok = zev:stop(zev_test_hello_app).

application_child_lifecycle_test() ->
    {ok, _} = zev:start(zev_test_worker_app, #{port => 0}),
    try
        ?assertMatch({200, _, <<"worker ready">>}, request(zev:port(zev_test_worker_app), <<"GET">>, <<"/">>)),
        Worker = whereis(zev_test_worker),
        Ref = monitor(process, Worker),
        exit(Worker, kill),
        receive {'DOWN', Ref, process, Worker, killed} -> ok after 1000 -> error(worker_not_stopped) end,
        await_restart(Worker, 100),
        ?assertMatch({200, _, _}, request(zev:port(zev_test_worker_app), <<"GET">>, <<"/">>))
    after ok = zev:stop(zev_test_worker_app)
    end,
    ?assertEqual(undefined, whereis(zev_test_worker)).

failed_listener_cleans_children_test() ->
    {ok, _} = zev:start(zev_test_hello_app, #{port => 0}),
    try
        ?assertMatch({error, _}, zev:start(zev_test_worker_app, #{port => zev:port(zev_test_hello_app)})),
        ?assertEqual(undefined, whereis(zev_test_worker)),
        ?assertMatch({200, _, _}, request(zev:port(zev_test_hello_app), <<"GET">>, <<"/">>)),
        {ok, _} = zev:start(zev_test_worker_app, #{port => 0}),
        ok = zev:stop(zev_test_worker_app)
    after ok = zev:stop(zev_test_hello_app)
    end.

embedded_ownership_test() ->
    {ok, _} = application:ensure_all_started(zev),
    {ok, Parent} = zev_test_parent_sup:start_link(),
    Port = zev:port(zev_test_hello_app),
    try
        ?assertEqual({error, not_found}, zev:stop(zev_test_hello_app)),
        ?assertMatch({200, _, _}, request(Port, <<"GET">>, <<"/">>))
    after gen_server:stop(Parent)
    end,
    ?assertMatch({error, econnrefused}, gen_tcp:connect({127, 0, 0, 1}, Port, [], 1000)).

asset_and_template_discovery_test() ->
    with_directory(fun(Dir) ->
        ok = file:write_file(filename:join(Dir, "main.css"), <<"body { color: red; }">>),
        ok = file:write_file(filename:join(Dir, ".secret"), <<"private">>),
        ok = file:make_symlink("main.css", filename:join(Dir, "alias.css")),
        ok = file:make_dir(filename:join(Dir, "nested")),
        ok = file:write_file(filename:join([Dir, "nested", "hello.mustache"]), <<"Hello {{data.name}}">>),
        ?assertEqual([<<"main.css">>, <<"nested/hello.mustache">>], [N || {N, _} <- zev_files:scan(Dir)]),
        Loaded = zev_mustache:discover(Dir),
        ?assertEqual(<<"Hello &lt;Ada&gt;">>, zev_mustache:render(<<"nested/hello">>, #{data => #{name => <<"<Ada>">>}}, Loaded)),
        App = zev:compile(zev_test_hello_app, #{static => #{directory => Dir, prefix => <<"/assets">>}, views => false}),
        Css = zev_web:handle(App, zev_web:request(get, <<"/assets/main.css">>)),
        ?assertMatch(#{status := 200, headers := #{<<"content-type">> := <<"text/css; charset=utf-8">>}}, Css),
        ?assertMatch(#{status := 404}, zev_web:handle(App, zev_web:request(get, <<"/assets/.secret">>))),
        ?assertMatch(#{status := 404}, zev_web:handle(App, zev_web:request(get, <<"/assets/alias.css">>))),
        ?assertMatch(#{status := 400}, zev_web:handle(App, zev_web:request(get, <<"/assets/%2e%2e/main.css">>))),
        ?assertError({static_size_limit, 1}, zev:compile(zev_test_hello_app, #{static => #{directory => Dir, max_bytes => 1}}))
    end).

await_restart(_Old, 0) -> error(worker_not_restarted);
await_restart(Old, N) ->
    case whereis(zev_test_worker) of
        Pid when is_pid(Pid), Pid =/= Old -> ok;
        _ -> receive after 10 -> await_restart(Old, N - 1) end
    end.

with_port(Value, Fun) ->
    Before = os:getenv("PORT"),
    set_port(Value),
    try Fun() after set_port(Before) end.
set_port(false) -> os:unsetenv("PORT");
set_port(Value) -> os:putenv("PORT", Value).

with_directory(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-test-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    try Fun(Dir) after file:del_dir_r(Dir) end.

request(Port, Method, Path) ->
    request(Port, Method, Path, [], <<>>).

request(Port, Method, Path, RequestHeaders, Body0) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 2000),
    try
        ok = gen_tcp:send(Socket, [Method, <<" ">>, Path,
            <<" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n">>, RequestHeaders,
            <<"\r\n">>, Body0]),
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

api_options_test() ->
    App = zev:compile(zev_test_hello_app, #{port => 0, early_errors => json,
        error_handler => fun zev_api:framework_error/1}),
    #{status := 404, body := Body} = zev_web:handle(App, zev_web:request(get, ~"/missing")),
    ?assertEqual(#{~"error" => ~"not_found"}, json:decode(iolist_to_binary(Body))).
