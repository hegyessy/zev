-module(zev_httpc_probe_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

%% Run this unchanged against each implementation in a fresh Erlang VM.
configuration_redaction_test() ->
    Secret = ~"sb_secret_private_probe",
    Client = zev_supabase:new(#{url => ~"https://localhost", key => Secret}),
    ?assertEqual(secret, zev_supabase:key_type(Client)),
    ?assertEqual(nomatch, binary:match(printed(Client), Secret)),
    try zev_supabase:new(#{url => ~"http://invalid", key => Secret}) of
        _ -> error(accepted_invalid_origin)
    catch error:Reason:Stack ->
        ?assertEqual({invalid_option, supabase, url, expected_https_origin}, Reason),
        ?assertEqual(nomatch, binary:match(printed({Reason, Stack}), Secret))
    end,
    ?assertError({invalid_option, supabase, timeout, expected_positive_integer},
        zev_supabase:new(#{url => ~"https://localhost", key => Secret, timeout => 0})).

%% This must precede all network tests: exercise lazy inets/profile startup in
%% parallel in each fresh VM, without a warmed-up first request hiding a race.
cold_parallel_first_requests_test() ->
    with_server(fun(_) -> reply(200, []) end, fun(Client) ->
        Ref = make_ref(), Owner = self(),
        Workers = [spawn(fun() ->
            receive {Ref, go} -> Owner ! {Ref, self(), req(Client)} end
        end) || _ <- lists:seq(1, 4)],
        lists:foreach(fun(Pid) -> Pid ! {Ref, go} end, Workers),
        lists:foreach(fun(Pid) ->
            receive {Ref, Pid, Result} -> ?assertEqual({ok, 200, []}, Result)
            after 2000 -> error(cold_parallel_request_timeout) end
        end, Workers)
    end).

rest_wire_contract_test() ->
    Ref = make_ref(), Owner = self(),
    Handler = fun(Request) -> Owner ! {Ref, Request}, reply(201, #{~"ok" => true}) end,
    with_server(Handler, fun(Client) ->
        ?assertEqual({ok, 201, #{~"ok" => true}}, zev_supabase:request(Client, post,
            ~"/rest/v1/todos", [{~"owner_id", ~"eq.a&b"}, {~"label", ~"two words"}],
            {user, ~"alice.jwt"}, #{~"title" => ~"a & b"})),
        Request = received(Ref),
        {Target, Headers, Body} = request_parts(Request),
        [~"POST", PathAndQuery, ~"HTTP/1.1"] = binary:split(Target, ~" ", [global]),
        [~"/rest/v1/todos", Query] = binary:split(PathAndQuery, ~"?"),
        ?assertEqual([{~"owner_id", ~"eq.a&b"}, {~"label", ~"two words"}],
            uri_string:dissect_query(Query)),
        ?assertEqual(~"sb_publishable_test", maps:get(~"apikey", Headers)),
        ?assertEqual(~"Bearer alice.jwt", maps:get(~"authorization", Headers)),
        ?assertEqual(~"return=representation", maps:get(~"prefer", Headers)),
        ?assertEqual(~"application/json", maps:get(~"content-type", Headers)),
        ?assertEqual(#{~"title" => ~"a & b"}, json:decode(Body)),
        ?assertEqual({error, unavailable}, zev_supabase:request(Client, get,
            ~"https://elsewhere.invalid", [], anonymous, undefined)),
        ?assertEqual({error, unavailable}, zev_supabase:request(Client, get,
            ~"/auth/v1/user", [], {user, ~"bad\r\nInjected: yes"}, undefined))
    end).

rest_method_shapes_test() ->
    Ref = make_ref(), Owner = self(),
    Handler = fun(Request) -> Owner ! {Ref, Request}, reply(200, []) end,
    with_server(Handler, fun(Client) ->
        lists:foreach(fun({Method, Verb, Prefer}) ->
            Payload = #{~"title" => ~"method_probe"},
            ?assertEqual({ok, 200, []}, zev_supabase:request(Client, Method,
                ~"/rest/v1/todos", [], {user, ~"method.jwt"}, Payload)),
            {Target, Headers, Body} = request_parts(received(Ref)),
            ?assertEqual([Verb, ~"/rest/v1/todos", ~"HTTP/1.1"],
                binary:split(Target, ~" ", [global])),
            ?assertEqual(Payload, json:decode(Body)),
            ?assertEqual(Prefer, maps:get(~"prefer", Headers, undefined)),
            ?assertEqual(~"Bearer method.jwt", maps:get(~"authorization", Headers))
        end, [{patch, ~"PATCH", ~"return=representation"},
              {put, ~"PUT", undefined}, {delete, ~"DELETE", ~"return=representation"}])
    end).

auth_wire_contract_test() ->
    Ref = make_ref(), Owner = self(),
    UUID = ~"11111111-1111-1111-1111-111111111111",
    Handler = fun(Request) ->
        Owner ! {Ref, Request},
        {Target, _, _} = request_parts(Request),
        case binary:match(Target, ~"/auth/v1/user") of
            {_, _} -> reply(200, #{~"id" => UUID, ~"user_metadata" => #{~"admin" => true}});
            nomatch -> case binary:match(Target, ~"/auth/v1/logout") of
                {_, _} -> reply(204, null);
                nomatch -> reply(200, #{~"access_token" => ~"access.jwt",
                    ~"refresh_token" => ~"refresh.jwt", ~"expires_in" => 3600})
            end
        end
    end,
    with_server(Handler, fun(Client) ->
        ?assertMatch({ok, #{~"access_token" := ~"access.jwt", ~"expires_at" := _}},
            zev_supabase_auth:sign_in(Client, ~"person@example.test", ~"password_probe")),
        {Login, LoginHeaders, LoginBody} = request_parts(received(Ref)),
        ?assertNotEqual(nomatch, binary:match(Login, ~"grant_type=password")),
        ?assertNot(maps:is_key(~"authorization", LoginHeaders)),
        ?assertEqual(#{~"email" => ~"person@example.test", ~"password" => ~"password_probe"},
            json:decode(LoginBody)),
        ?assertMatch({ok, _}, zev_supabase_auth:refresh(Client, ~"refresh.jwt")),
        {Refresh, _, RefreshBody} = request_parts(received(Ref)),
        ?assertNotEqual(nomatch, binary:match(Refresh, ~"grant_type=refresh_token")),
        ?assertEqual(#{~"refresh_token" => ~"refresh.jwt"}, json:decode(RefreshBody)),
        ?assertEqual({ok, UUID}, zev_supabase_auth:user(Client, ~"access.jwt")),
        {_, UserHeaders, _} = request_parts(received(Ref)),
        ?assertEqual(~"Bearer access.jwt", maps:get(~"authorization", UserHeaders)),
        ?assertEqual(ok, zev_supabase_auth:sign_out(Client, ~"access.jwt")),
        {Logout, _, _} = request_parts(received(Ref)),
        ?assertNotEqual(nomatch, binary:match(Logout, ~"scope=local"))
    end).

credentials_cookies_and_concurrency_test() ->
    Handler = fun(Request) ->
        {_, Headers, _} = request_parts(Request),
        Body = #{~"key" => maps:get(~"apikey", Headers),
            ~"auth" => maps:get(~"authorization", Headers, null),
            ~"cookie" => maps:get(~"cookie", Headers, null)},
        [Head, Payload] = binary:split(iolist_to_binary(reply(200, Body)), ~"\r\n\r\n"),
        [Head, ~"\r\nSet-Cookie: probe=private; Path=/; Secure\r\n\r\n", Payload]
    end,
    with_server(Handler, fun(Client) ->
        Other = new_at(Client, ~"sb_publishable_other"),
        Secret = new_at(Client, ~"sb_secret_probe"),
        assert_identity(Client, {user, ~"alice.jwt"}, ~"sb_publishable_test", ~"Bearer alice.jwt"),
        assert_identity(Client, anonymous, ~"sb_publishable_test", null),
        assert_identity(Other, {user, ~"bob.jwt"}, ~"sb_publishable_other", ~"Bearer bob.jwt"),
        assert_identity(Secret, server, ~"sb_secret_probe", null),
        Ref = make_ref(), Owner = self(),
        Inputs = [{Client, {user, ~"alice.jwt"}, ~"sb_publishable_test", ~"Bearer alice.jwt"},
                  {Other, {user, ~"bob.jwt"}, ~"sb_publishable_other", ~"Bearer bob.jwt"},
                  {Client, anonymous, ~"sb_publishable_test", null},
                  {Secret, server, ~"sb_secret_probe", null}],
        lists:foreach(fun({C, Auth, Key, Token}) -> spawn(fun() ->
            Owner ! {Ref, Key, Token, zev_supabase:request(C, get, ~"/rest/v1/todos", [], Auth, undefined)}
        end) end, Inputs),
        lists:foreach(fun({_, _, Key, Token}) ->
            receive {Ref, Key, Token, Result} ->
                ?assertEqual({ok, 200, #{~"key" => Key, ~"auth" => Token, ~"cookie" => null}}, Result)
            after 2000 -> error(concurrent_request_timeout) end
        end, Inputs)
    end).

trust_and_hostname_isolation_test() ->
    with_server(fun(_) -> reply(200, []) end, fun(Client) ->
        ?assertEqual({ok, 200, []}, req(Client)),
        ?assertEqual({error, unavailable}, req(Client#{trust => system})),
        ?assertEqual({error, unavailable}, req(Client#{host => ~"127.0.0.1"})),
        ?assertEqual({ok, 200, []}, req(Client)),
        Ref = make_ref(), Owner = self(),
        lists:foreach(fun({Tag, C}) -> spawn(fun() -> Owner ! {Ref, Tag, req(C)} end) end,
            [{trusted, Client}, {untrusted, Client#{trust => system}}]),
        receive {Ref, trusted, A} -> ?assertEqual({ok, 200, []}, A)
        after 2000 -> error(trusted_request_timeout) end,
        receive {Ref, untrusted, B} -> ?assertEqual({error, unavailable}, B)
        after 2000 -> error(untrusted_request_timeout) end
    end).

keepalive_connection_and_trust_isolation_test() ->
    Ref = make_ref(), Owner = self(),
    Stream = fun(Socket) ->
        ok = ssl:send(Socket, ~"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\n[]"),
        %% A pooled follow-up request would return {ok, RequestBytes}; an
        %% abandoned idle socket would time out. A one-shot call must close it.
        Owner ! {Ref, socket_result, ssl:recv(Socket, 0, 1500)}
    end,
    zev_httpc_probe_tls:with_server(fun(_) -> {stream, Stream} end, #{timeout => 500}, fun(Client) ->
        ?assertEqual({ok, 200, []}, req(Client)),
        ?assertEqual({error, unavailable}, req(Client#{trust => system})),
        receive {Ref, socket_result, Result} -> ?assertEqual({error, closed}, Result)
        after 1700 -> error(completed_request_left_socket_open) end,
        ?assertEqual({ok, 200, []}, req(Client)),
        receive {Ref, socket_result, Result2} -> ?assertEqual({error, closed}, Result2)
        after 1700 -> error(second_request_left_socket_open) end
    end).

redirect_not_followed_test() ->
    Ref = make_ref(), Owner = self(),
    with_server(fun(_) -> Owner ! {Ref, redirected}, reply(200, []) end, fun(Target) ->
        URL = origin(Target),
        Redirect = [~"HTTP/1.1 307 Redirect\r\nLocation: ", URL,
            ~"/rest/v1/stolen\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"],
        with_server(fun(_) -> Redirect end, fun(Client) ->
            ?assertEqual({error, unavailable}, zev_supabase:request(Client, post,
                ~"/auth/v1/token", [], anonymous, #{~"password" => ~"probe_password"}))
        end),
        receive {Ref, redirected} -> error(redirect_followed) after 150 -> ok end
    end).

post_503_not_retried_test() ->
    Ref = make_ref(), Owner = self(),
    Handler = fun(_) ->
        Owner ! {Ref, seen},
        ~"HTTP/1.1 503 Busy\r\nRetry-After: 0\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
    end,
    with_server(Handler, fun(Client) ->
        ?assertEqual({ok, 503, null}, zev_supabase:request(Client, post,
            ~"/auth/v1/token", [], anonymous, #{~"auth_code" => ~"single_use_probe"})),
        ?assertEqual(seen, received(Ref)),
        receive {Ref, seen} -> error(post_was_retried) after 200 -> ok end
    end).

dropped_post_not_retried_test() ->
    Ref = make_ref(), Owner = self(),
    with_server(fun(_) -> Owner ! {Ref, seen}, <<>> end, fun(Client) ->
        ?assertMatch({error, _}, zev_supabase:request(Client, post,
            ~"/auth/v1/token", [], anonymous, #{~"auth_code" => ~"single_use_probe"})),
        ?assertEqual(seen, received(Ref)),
        receive {Ref, seen} -> error(dropped_post_was_retried) after 200 -> ok end
    end).

complete_request_deadline_test() ->
    Ref = make_ref(), Owner = self(),
    Stream = fun(Socket) ->
        ok = ssl:send(Socket, ~"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n"),
        Owner ! {Ref, streaming},
        lists:foreach(fun(C) -> timer:sleep(40), ssl:send(Socket, <<C>>) end, "[123]")
    end,
    zev_httpc_probe_tls:with_server(fun(_) -> {stream, Stream} end, #{timeout => 120}, fun(Client) ->
        Start = erlang:monotonic_time(millisecond),
        ?assertEqual({error, unavailable}, req(Client)),
        ?assert(erlang:monotonic_time(millisecond) - Start < 500),
        ?assertEqual(streaming, received(Ref))
    end).

caller_exit_closes_socket_test() ->
    Ref = make_ref(), Owner = self(),
    Stream = fun(Socket) ->
        Owner ! {Ref, started},
        Result = ssl:recv(Socket, 0, 1400),
        Owner ! {Ref, closed, Result, erlang:monotonic_time(millisecond)}
    end,
    %% The ordinary request deadline must not be able to satisfy this check.
    zev_httpc_probe_tls:with_server(fun(_) -> {stream, Stream} end, #{timeout => 5000}, fun(Client) ->
        {Caller, Monitor} = spawn_monitor(fun() -> req(Client) end),
        ?assertEqual(started, received(Ref)),
        KilledAt = erlang:monotonic_time(millisecond),
        exit(Caller, kill),
        receive {'DOWN', Monitor, process, Caller, killed} -> ok after 1000 -> error(caller_still_alive) end,
        receive {Ref, closed, Result, ClosedAt} ->
            ?assertEqual({error, closed}, Result),
            ?assert(ClosedAt - KilledAt < 1400)
        after 1500 -> error(caller_exit_did_not_close_socket) end
    end).

body_limits_and_errors_test() ->
    Large = iolist_to_binary(json:encode(#{~"large" => binary:copy(~"x", 16384)})),
    lists:foreach(fun(Status) ->
        Response = [~"HTTP/1.1 ", integer_to_binary(Status),
            ~" Response\r\nContent-Length: ", integer_to_binary(byte_size(Large)),
            ~"\r\nConnection: close\r\n\r\n", Large],
        zev_httpc_probe_tls:with_server(fun(_) -> Response end, #{max_body => 1024}, fun(Client) ->
            ?assertEqual({error, response_too_large}, req(Client))
        end)
    end, [200, 201, 401, 503]),
    with_server(fun(_) -> ~"HTTP/1.1 200 OK\r\nContent-Length: 9\r\nConnection: close\r\n\r\nnot json!" end,
        fun(Client) -> ?assertEqual({error, invalid_response}, req(Client)) end),
    with_server(fun(_) -> reply(401, #{~"error" => ~"password_probe secret_provider_detail"}) end,
        fun(Client) ->
            ?assertEqual({ok, 401, null}, req(Client)),
            ?assertEqual({error, unauthorized}, zev_supabase_auth:sign_in(Client, ~"probe", ~"password_probe"))
        end).

assert_identity(Client, Auth, Key, Token) ->
    ?assertEqual({ok, 200, #{~"key" => Key, ~"auth" => Token, ~"cookie" => null}},
        zev_supabase:request(Client, get, ~"/rest/v1/todos", [], Auth, undefined)).
new_at(Client, Key) ->
    zev_supabase:new(#{url => origin(Client), key => Key,
        cacertfile => filename:join(os:getenv("ZEV_HTTPC_PROBE_ROOT"), "apps/zev_supabase/test/fixtures/ca.crt")}).
origin(Client) -> iolist_to_binary([~"https://localhost:", integer_to_binary(maps:get(port, Client))]).
request_parts(Request) ->
    [Head, Body] = binary:split(Request, ~"\r\n\r\n"),
    [Target | Lines] = binary:split(Head, ~"\r\n", [global]),
    Headers = maps:from_list([begin [Name, Value] = binary:split(Line, ~":"),
        {string:lowercase(Name), string:trim(Value)} end || Line <- Lines]),
    {Target, Headers, Body}.
received(Ref) -> receive {Ref, Value} -> Value after 2000 -> error(missing_fixture_event) end.
printed(Term) -> iolist_to_binary(io_lib:format("~p", [Term])).
reply(Status, Body) -> zev_httpc_probe_tls:reply(Status, Body).
with_server(Handler, Fun) -> zev_httpc_probe_tls:with_server(Handler, Fun).
req(Client) -> zev_supabase:request(Client, get, ~"/rest/v1/todos", [], anonymous, undefined).
