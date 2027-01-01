-module(zev_session_tests).
-include_lib("eunit/include/eunit.hrl").

with_store(Test) ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    try Test(Pid) after gen_server:stop(Pid) end.
config(Pid) -> #{store => {zev_session_memory, Pid}, namespace => <<"test">>, origin => <<"https://app.test">>}.
run(Pid, Cookie, Handler) ->
    Middleware = zev_session:middleware(config(Pid)),
    Ctx = #{request => #{method => <<"GET">>, headers => #{<<"cookie">> => Cookie}}, state => #{}},
    Middleware(Ctx, Handler).
set() -> fun(_) -> zev_session:put(color, blue, zev_http:text(<<"ok">>)) end.
cookie(#{cookies := Cookies}) ->
    {Id, _} = maps:get(<<"__Host-zev_test">>, Cookies), <<"__Host-zev_test=", Id/binary>>.

take_once_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Parent = self(),
    Worker = spawn(fun() -> run(Pid, Cookie, fun(Ctx) ->
        Parent ! ready,
        receive go -> ok end,
        Parent ! {loser, zev_session:take(color, Ctx)},
        zev_http:text(~"done")
    end) end),
    receive ready -> ok after 1000 -> error(no_worker) end,
    Renewed = run(Pid, Cookie, fun(Ctx) ->
        ?assertEqual({ok, blue}, zev_session:take(color, Ctx)),
        ?assertEqual(undefined, zev_session:get(color, Ctx)),
        ?assertEqual(not_found, zev_session:take(color, Ctx)),
        Worker ! go,
        receive {loser, Lost} -> ?assertEqual(not_found, Lost) after 1000 -> error(stuck) end,
        zev_session:renew(#{user => ada}, zev_http:text(~"ok"))
    end),
    ?assertNotEqual(Cookie, cookie(Renewed))
end).

take_survives_exception_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    ?assertError(failed, run(Pid, Cookie, fun(Ctx) ->
        {ok, blue} = zev_session:take(color, Ctx),
        error(failed)
    end)),
    run(Pid, Cookie, fun(Ctx) ->
        ?assertEqual(not_found, zev_session:take(color, Ctx)),
        zev_http:text(~"ok")
    end)
end).

lifecycle_test() -> with_store(fun(Pid) ->
    Empty = run(Pid, <<>>, fun(_) -> zev_http:text(<<"ok">>) end),
    ?assertNot(maps:is_key(cookies, Empty)),
    First = run(Pid, <<>>, set()), Cookie = cookie(First),
    ?assertMatch(#{<<"__Host-zev_test">> := {_, #{secure := true, http_only := true, path := <<"/">>, same_site := lax}}}, maps:get(cookies, First)),
    ?assertNot(maps:is_key(zev_session, First)),
    Read = run(Pid, Cookie, fun(Ctx) ->
        ?assertEqual(blue, zev_session:get(color, Ctx)),
        ?assertEqual(#{}, maps:get(state, Ctx)),
        zev_http:text(<<"ok">>) end),
    ?assertNot(maps:is_key(cookies, Read)),
    LoggedOut = run(Pid, Cookie, fun(_) -> zev_session:clear(zev_http:text(<<"bye">>)) end),
    ?assertMatch(#{<<"__Host-zev_test">> := {<<>>, #{max_age := 0}}}, maps:get(cookies, LoggedOut)),
    run(Pid, Cookie, fun(Ctx) -> ?assertEqual(undefined, zev_session:get(color, Ctx)), zev_http:text(<<"ok">>) end)
end).

renewal_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    New = run(Pid, Cookie, fun(_) -> zev_session:renew(#{user => ada}, zev_http:redirect(<<"/">>)) end),
    NewCookie = cookie(New), ?assertNotEqual(Cookie, NewCookie),
    run(Pid, NewCookie, fun(Ctx) ->
        ?assertEqual(ada, zev_session:get(user, Ctx)),
        ?assertEqual(undefined, zev_session:get(color, Ctx)), zev_http:text(<<"ok">>) end),
    run(Pid, Cookie, fun(Ctx) -> ?assertEqual(undefined, zev_session:get(user, Ctx)), zev_http:text(<<"ok">>) end)
end).

revocation_on_unauthorized_response_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Response = run(Pid, Cookie, fun(_) -> zev_session:clear(zev_http:text(401, <<"Access revoked">>)) end),
    ?assertMatch(#{status := 401, cookies := #{<<"__Host-zev_test">> := {<<>>, #{max_age := 0}}}}, Response),
    run(Pid, Cookie, fun(Ctx) -> ?assertEqual(undefined, zev_session:get(color, Ctx)), zev_http:text(<<>>)
    end)
end).

unrelated_quoted_cookies_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Response = run(Pid, <<Cookie/binary, "; preferences=\"compact\"; empty=\"\"">>, fun(Ctx) ->
        ?assertEqual(blue, zev_session:get(color, Ctx)), zev_http:text(<<"ok">>) end),
    ?assertMatch(#{status := 200}, Response),
    lists:foreach(fun(Value) ->
        ?assertMatch(#{status := 200}, run(Pid, <<"preferences=", Value/binary>>, set())),
        Header = <<"preferences=", Value/binary, "; ", Cookie/binary>>,
        ?assertMatch(#{status := 200}, run(Pid, Header, fun(Ctx) ->
            ?assertEqual(blue, zev_session:get(color, Ctx)), zev_http:text(~"ok")
        end))
    end, [<<$", "broken">>, ~"with,comma", ~"two words", <<255>>])
end).

bare_rejection_does_not_touch_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Rows = maps:get(rows, sys:get_state(Pid)),
    timer:sleep(2),
    run(Pid, Cookie, fun(_) -> zev_http:text(403, <<"Denied">>) end),
    ?assertEqual(Rows, maps:get(rows, sys:get_state(Pid))),
    Response = run(Pid, <<>>, fun(_) -> zev_http:text(403, <<"Denied">>) end),
    ?assertNot(maps:is_key(cookies, Response)),
    ?assertEqual(Rows, maps:get(rows, sys:get_state(Pid)))
end).

invalid_cookies_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    lists:foreach(fun(Bad) ->
        ?assertMatch(#{status := 400}, run(Pid, Bad, fun(_) -> error(handler_must_not_run) end))
    end, [<<Cookie/binary, "; ", Cookie/binary>>, <<"__Host-zev_test=abc">>,
        <<Cookie/binary, "\n">>, <<"__Host-zev_test=\"", (binary:copy(<<"A">>, 64))/binary, "\"">>, <<"__Host-zev_test">>,
        <<Cookie/binary, "; __Host-zev_test =abc">>, <<Cookie/binary, "; other=", 0>>,
        binary:copy(~"x", 8193)]),
    Invented = <<"__Host-zev_test=", (binary:copy(<<"A">>, 64))/binary>>,
    ?assertNotEqual(Invented, cookie(run(Pid, Invented, set())))
end).

late_response_test_() ->
    [?_test(late_response(Action, Transition)) || Action <- [read, write, renew], Transition <- [clear, renew]].
late_response(Action, Transition) -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Parent = self(),
    Slow = spawn(fun() -> Parent ! {self(), run(Pid, Cookie, fun(_) ->
        Parent ! ready, receive finish -> ok end,
        case Action of
            read -> zev_http:text(<<"ok">>);
            write -> zev_session:put(color, red, zev_http:text(<<"ok">>));
            renew -> zev_session:renew(#{user => old}, zev_http:text(<<"ok">>))
        end end)} end),
    receive ready -> ok after 1000 -> error(timeout) end,
    run(Pid, Cookie, fun(_) -> case Transition of
        clear -> zev_session:clear(zev_http:text(<<"bye">>));
        renew -> zev_session:renew(#{user => new}, zev_http:text(<<"renewed">>))
    end end),
    Slow ! finish,
    receive {Slow, Response} ->
        ?assertEqual(409, maps:get(status, Response)),
        ?assertNot(maps:is_key(cookies, Response))
    after 1000 -> error(timeout) end
end).

%% A retiring key cannot prove which operation won the race.
late_clear_test_() ->
    [?_test(late_clear(Transition)) || Transition <- [clear, renew, expire]].
late_clear(Transition) ->
    {ok, Pid} = zev_session_memory:start_link(#{idle_timeout_ms => 200}),
    try
        Cookie = cookie(run(Pid, <<>>, set())),
        Response = run(Pid, Cookie, fun(Ctx) ->
            ?assertEqual(blue, zev_session:get(color, Ctx)),
            case Transition of
                clear -> run(Pid, Cookie, fun(_) -> zev_session:clear(zev_http:text(~"first")) end);
                renew -> run(Pid, Cookie, fun(_) -> zev_session:renew(#{}, zev_http:text(~"renewed")) end);
                expire -> timer:sleep(250)
            end,
            zev_session:clear(zev_http:redirect(~"/signed-out"))
        end),
        ?assertMatch(#{status := 409, headers := #{~"cache-control" := ~"no-store"}}, Response),
        ?assertNot(maps:is_key(cookies, Response)),
        ?assertNot(maps:is_key(~"location", maps:get(headers, Response))),
        run(Pid, Cookie, fun(Ctx) ->
            ?assertEqual(undefined, zev_session:get(color, Ctx)), zev_http:text(<<>>)
        end)
    after gen_server:stop(Pid) end.

stale_cookie_after_renewal_test() -> with_store(fun(Pid) ->
    Old = cookie(run(Pid, <<>>, set())),
    New = cookie(run(Pid, Old, fun(_) ->
        zev_session:renew(#{user => ada}, zev_http:text(~"renewed"))
    end)),
    Reply = run(Pid, Old, fun(_) -> zev_session:clear(zev_http:text(~"done")) end),
    ?assertMatch(#{status := 200, cookies := #{~"__Host-zev_test" := {<<>>, #{max_age := 0}}}}, Reply),
    run(Pid, New, fun(Ctx) ->
        ?assertEqual(ada, zev_session:get(user, Ctx)), zev_http:text(<<>>)
    end)
end).

sequential_clear_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    [begin
        Reply = run(Pid, Cookie, fun(_) -> zev_session:clear(zev_http:text(~"done")) end),
        ?assertMatch(#{status := 200, cookies := #{~"__Host-zev_test" := {<<>>, #{max_age := 0}}}}, Reply)
    end || _ <- [first, second]]
end).

%% A store that cannot answer has
%% not confirmed the logout, so the cookie stays and the response says so.
failed_clear_does_not_report_success_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    Cookie = cookie(run(Pid, <<>>, set())),
    Response = run(Pid, Cookie, fun(_) ->
        gen_server:stop(Pid),
        zev_session:clear(zev_http:text(~"Signed out"))
    end),
    ?assertMatch(#{status := 503, headers := #{~"cache-control" := ~"no-store"}}, Response),
    ?assertNot(maps:is_key(cookies, Response)),
    ?assertEqual(nomatch, binary:match(maps:get(body, Response), ~"Signed out")).

%% A save overlaps a request that only reads. An ordinary response survives;
%% a stream does not, because its guard is bound to the version it read.
read_overlapped_by_save_test_() ->
    [?_test(read_overlapped_by_save(Kind)) || Kind <- [text, ensure, stream]].
read_overlapped_by_save(Kind) -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Parent = self(),
    Slow = spawn(fun() -> Parent ! {self(), run(Pid, Cookie, fun(_) ->
        Parent ! ready, receive finish -> ok end,
        case Kind of
            text -> zev_http:text(~"mine");
            ensure -> zev_session:ensure(zev_http:text(~"mine"));
            stream -> zev_sse:response([private], fun() -> close end)
        end end)} end),
    receive ready -> ok after 1000 -> error(timeout) end,
    run(Pid, Cookie, fun(_) -> zev_session:put(color, red, zev_http:text(~"saved")) end),
    Rows = maps:get(rows, sys:get_state(Pid)),
    Slow ! finish,
    Response = receive {Slow, Reply} -> Reply after 1000 -> error(timeout) end,
    case Kind of
        stream ->
            ?assertMatch(#{status := 409}, Response),
            ?assertNot(maps:is_key(stream, Response));
        _ -> ?assertMatch(#{status := 200, body := ~"mine"}, Response)
    end,
    ?assertMatch(#{headers := #{~"cache-control" := ~"no-store"}}, Response),
    ?assertNot(maps:is_key(cookies, Response)),
    %% The reader neither extended nor replaced what the save stored.
    ?assertEqual(Rows, maps:get(rows, sys:get_state(Pid)))
end).

intentional_error_commits_but_exception_discards_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    run(Pid, Cookie, fun(_) -> zev_session:put(color, red, zev_http:text(422, <<"invalid">>)) end),
    ?assertError(broken, run(Pid, Cookie, fun(_) ->
        _ = zev_session:clear(zev_http:text(<<>>)), error(broken) end)),
    run(Pid, Cookie, fun(Ctx) -> ?assertEqual(red, zev_session:get(color, Ctx)), zev_http:text(<<>>)
    end)
end).

outage_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    Cookie = cookie(run(Pid, <<>>, set())), gen_server:stop(Pid),
    ?assertMatch(#{status := 503}, run(Pid, Cookie, fun(_) -> error(must_not_run) end)),
    ?assertMatch(#{status := 503}, run(Pid, <<>>, set())).

expired_response_test_() ->
    [?_test(expired_response(Action)) || Action <- [read, write, renew]].
expired_response(Action) ->
    {ok, Pid} = zev_session_memory:start_link(#{idle_timeout_ms => 30}),
    try
        Cookie = cookie(run(Pid, <<>>, set())),
        Response = run(Pid, Cookie, fun(Ctx) ->
            ?assertEqual(blue, zev_session:get(color, Ctx)),
            timer:sleep(45),
            case Action of
                read -> zev_http:text(<<"ok">>);
                write -> zev_session:put(color, red, zev_http:text(<<"ok">>));
                renew -> zev_session:renew(#{user => ada}, zev_http:text(<<"ok">>))
            end
        end),
        ?assertMatch(#{status := 409, headers := #{<<"cache-control">> := <<"no-store">>}}, Response),
        ?assertNot(maps:is_key(cookies, Response)),
        run(Pid, Cookie, fun(Ctx) ->
            ?assertEqual(undefined, zev_session:get(color, Ctx)), zev_http:text(<<>>)
        end)
    after gen_server:stop(Pid) end.

failed_commit_does_not_report_success_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    try
        Cookie = cookie(run(Pid, <<>>, set())),
        Response = run(Pid, Cookie, fun(_) ->
            gen_server:stop(Pid),
            zev_session:put(color, red, zev_http:text(<<"Saved successfully">>))
        end),
        ?assertMatch(#{status := 503, headers := #{<<"cache-control">> := <<"no-store">>}}, Response),
        ?assertNot(maps:is_key(cookies, Response)),
        ?assertEqual(nomatch, binary:match(maps:get(body, Response), <<"Saved successfully">>))
    after case is_process_alive(Pid) of true -> gen_server:stop(Pid); false -> ok end end.

config_test() ->
    C = config(self()),
    ?assertError({invalid_option, sessions, origin, https_required}, zev_session:middleware(C#{origin => <<"http://app.test">>})),
    ?assertError({invalid_option, sessions, origin, development_requires_loopback_http}, zev_session:middleware(C#{origin => <<"http://app.test">>, development_http => true})),
    ?assertError({invalid_option, sessions, namespace, expected_cookie_namespace}, zev_session:middleware(C#{namespace => <<"bad;name">>})),
    M = zev_session:middleware(C#{origin => <<"http://localhost:4000">>, development_http => true}),
    ?assert(is_function(M, 2)).

stream_guard_test() -> with_store(fun(Pid) ->
    Stream = fun(_) -> zev_sse:response([private], fun() -> close end) end,
    Cookie = cookie(run(Pid, <<>>, set())),
    #{stream := #{authorize := Guard}} = run(Pid, Cookie, Stream),
    ?assert(Guard()),
    Rows = maps:get(rows, sys:get_state(Pid)),
    ?assert(Guard()),
    ?assertEqual(Rows, maps:get(rows, sys:get_state(Pid))),
    run(Pid, Cookie, fun(_) -> zev_session:clear(zev_http:text(<<>>)) end),
    ?assertNot(Guard()),
    Ensured = run(Pid, <<>>, fun(Ctx) -> zev_session:ensure(Stream(Ctx)) end),
    #{stream := #{authorize := FreshGuard}} = Ensured,
    ?assert(FreshGuard()),
    run(Pid, cookie(Ensured), fun(_) -> zev_session:renew(#{}, zev_http:text(<<>>)) end),
    ?assertNot(FreshGuard()),
    ?assertError(stream_session_mutation, run(Pid, <<>>, fun(Ctx) ->
        zev_session:put(user, ada, Stream(Ctx)) end))
end).

stream_expiry_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{idle_timeout_ms => 30}),
    try
        Cookie = cookie(run(Pid, <<>>, set())),
        #{stream := #{authorize := Guard}} = run(Pid, Cookie,
            fun(_) -> zev_sse:response([private], fun() -> close end) end),
        ?assert(Guard()),
        timer:sleep(40),
        ?assertNot(Guard())
    after gen_server:stop(Pid) end.

guard_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Parent = self(),
    run(Pid, Cookie, fun(Ctx) ->
        Parent ! {guard, zev_session:guard(Ctx)},
        zev_http:text(~"ok")
    end),
    Guard = receive {guard, G} -> G after 1000 -> error(guard_timeout) end,
    Rows = maps:get(rows, sys:get_state(Pid)),
    ?assert(Guard()),
    ?assert(Guard()),
    ?assertEqual(Rows, maps:get(rows, sys:get_state(Pid))),
    run(Pid, Cookie, fun(_) -> zev_session:put(color, red, zev_http:text(~"ok")) end),
    ?assertNot(Guard()),
    ?assertError(session_middleware_required, zev_session:guard(#{}))
end).

guard_outage_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    try
        Cookie = cookie(run(Pid, <<>>, set())),
        Parent = self(),
        run(Pid, Cookie, fun(Ctx) ->
            Parent ! {guard, zev_session:guard(Ctx)},
            zev_http:text(~"ok")
        end),
        Guard = receive {guard, G} -> G after 1000 -> error(guard_timeout) end,
        ?assert(Guard()),
        gen_server:stop(Pid),
        ?assertNot(Guard())
    after case is_process_alive(Pid) of true -> gen_server:stop(Pid); false -> ok end end.

header_boundary_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Padding = binary:copy(~"x", 8192 - byte_size(Cookie) - 4),
    AtLimit = <<Cookie/binary, "; a=", Padding/binary>>,
    ?assertMatch(#{status := 200}, run(Pid, AtLimit, fun(Ctx) ->
        ?assertEqual(blue, zev_session:get(color, Ctx)),
        zev_http:text(~"ok")
    end)),
    ?assertMatch(#{status := 400}, run(Pid, <<AtLimit/binary, "x">>, fun(_) -> error(unexpected) end))
end).

store_limit_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{max_sessions => 1, max_data_bytes => 128}),
    try
        TooLarge = run(Pid, <<>>, fun(_) ->
            zev_session:put(note, binary:copy(~"z", 512), zev_http:text(~"ok"))
        end),
        ?assertMatch(#{status := 500}, TooLarge),
        Cookie = cookie(run(Pid, <<>>, set())),
        Full = run(Pid, <<>>, set()),
        ?assertMatch(#{status := 503}, Full),
        [?assertNot(maps:is_key(cookies, Failed)) || Failed <- [TooLarge, Full]],
        ?assertMatch(#{status := 200}, run(Pid, Cookie, set()))
    after gen_server:stop(Pid) end.

middleware_contract_test() -> with_store(fun(Pid) ->
    C = config(Pid),
    Secure = zev_session:middleware(C#{same_site => none}),
    ?assertMatch(#{cookies := #{~"__Host-zev_test" := {_, #{same_site := none, secure := true}}}},
        Secure(#{request => #{headers => #{}}}, set())),
    ?assertError({invalid_option, sessions, same_site, none_requires_https},
        zev_session:middleware(C#{same_site => none, development_http => true, origin => ~"http://localhost"})),
    ?assertError(nested_session_middleware, run(Pid, <<>>, fun(Ctx) -> Secure(Ctx, set()) end)),
    ?assertError(session_change_after_clear, run(Pid, <<>>, fun(_) ->
        zev_session:put(color, blue, zev_session:clear(zev_http:text(~"ok")))
    end))
end).

late_json_logout_test() -> with_store(fun(Pid) ->
    Cookie = cookie(run(Pid, <<>>, set())),
    Session = zev_session:middleware((config(Pid))#{errors => json}),
    Request = #{request => #{method => ~"POST", headers => #{~"cookie" => Cookie}}, state => #{}},
    Reply = Session(Request, fun(Ctx) ->
        ?assertEqual(blue, zev_session:get(color, Ctx)),
        SignIn = run(Pid, Cookie, fun(_) -> zev_session:renew(#{user => ada}, zev_http:text(~"ok")) end),
        self() ! {renewed_cookie, cookie(SignIn)},
        zev_session:clear(zev_http:json(#{signed_out => true}))
    end),
    ?assertMatch(#{status := 409, headers := #{~"cache-control" := ~"no-store"}}, Reply),
    ?assertEqual(#{~"error" => ~"session_conflict"}, json:decode(iolist_to_binary(maps:get(body, Reply)))),
    ?assertNot(maps:is_key(cookies, Reply)),
    receive
        {renewed_cookie, Current} ->
            run(Pid, Current, fun(Ctx) ->
                ?assertEqual(ada, zev_session:get(user, Ctx)),
                zev_http:text(~"ok")
            end)
    after 1000 -> error(missing_renewal)
    end
end).

cookie_bytes_test() -> with_store(fun(Pid) ->
    Middleware = zev_session:middleware(config(Pid)),
    Status = fun(Header) ->
        Response = Middleware(#{request => #{headers => #{~"cookie" => Header}}, state => #{}},
            fun(_) -> zev_http:text(<<>>) end),
        maps:get(status, Response)
    end,
    Prefix = binary:copy(~"A", 31),
    Suffix = binary:copy(~"0", 32),
    lists:foreach(fun(C) ->
        HeaderStatus = case C of
            9 -> 200;
            _ when C < 32; C =:= 127 -> 400;
            _ -> 200
        end,
        ?assertEqual(HeaderStatus, Status(<<"other=a", C, "b">>)),
        IdStatus = case lists:member(C, "0123456789ABCDEF") of true -> 200; false -> 400 end,
        ?assertEqual(IdStatus, Status(<<"__Host-zev_test=", Prefix/binary, C, Suffix/binary>>))
    end, lists:seq(0, 255))
end).
