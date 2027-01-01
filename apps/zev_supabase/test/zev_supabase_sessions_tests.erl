-module(zev_supabase_sessions_tests).
-include_lib("eunit/include/eunit.hrl").

-define(USER, ~"123e4567-e89b-12d3-a456-426614174000").

concurrent_refresh_and_independent_handle_test() ->
    Parent = self(),
    Handler = handler(fun(Request) ->
        Parent ! {refresh_started, self(), Request},
        receive release -> response(200, tokens(~"rotated-access", ~"rotated-refresh", 3600)) end
    end, 204),
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        {ok, Other, ?USER} = login(Authority, ~"fresh@example.test"),
        async(first, fun() -> zev_supabase_sessions:access(Authority, Handle) end),
        Worker = receive {refresh_started, Pid, Request} ->
            ?assertNotEqual(nomatch, binary:match(Request, ~"initial-refresh")), Pid
        after 2000 -> error(refresh_not_started) end,
        async(second, fun() -> zev_supabase_sessions:context(Authority, Handle) end),
        await_waiters(Authority, 2, 100),
        ?assertEqual({ok, ?USER, ~"initial-access"}, zev_supabase_sessions:access(Authority, Other)),
        Worker ! release,
        ?assertEqual({ok, ?USER, ~"rotated-access"}, result(first)),
        {ok, Context} = result(second),
        assert_context(Context, ~"rotated-access"),
        {ok, FreshContext} = zev_supabase_sessions:context(Authority, Handle),
        assert_context(FreshContext, ~"rotated-access"),
        ?assertEqual({ok, ?USER, ~"rotated-access"}, zev_supabase_sessions:access(Authority, Handle)),
        receive {refresh_started, _, _} -> error(duplicate_refresh) after 0 -> ok end
    end).

logout_wins_inflight_refresh_test() ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(200, tokens(~"rotated-access", ~"rotated-refresh", 3600)) end
    end, 503),
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        async(access, fun() -> zev_supabase_sessions:context(Authority, Handle) end),
        Worker = receive {refresh_started, Pid} -> Pid after 2000 -> error(refresh_not_started) end,
        async(logout, fun() -> zev_supabase_sessions:logout(Authority, Handle) end),
        LogoutWorker = receive {refresh_started, OtherPid} -> OtherPid
            after 2000 -> error(logout_refresh_not_started) end,
        ?assertEqual({error, unauthorized}, result(access)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:context(Authority, Handle)),
        LogoutWorker ! release,
        ?assertEqual({error, unavailable}, result(logout)),
        Worker ! release,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle)),
        ?assertEqual(ok, zev_supabase_sessions:logout(Authority, Handle))
    end).

near_expiry_logout_uses_verified_fresh_token_test() ->
    Parent = self(),
    Base = handler(fun(_) -> response(200, tokens(~"logout-access", ~"logout-refresh", 3600)) end, 401),
    Handler = fun(Request) ->
        case binary:match(Request, ~"Bearer logout-access") of
            nomatch -> Base(Request);
            _ -> case Request of
                <<"GET /auth/v1/user ", _/binary>> ->
                    Parent ! logout_user_verified, Base(Request);
                <<"POST /auth/v1/logout?", _/binary>> ->
                    Parent ! logout_used_fresh_token, response(204, #{})
            end
        end
    end,
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        ?assertEqual(ok, zev_supabase_sessions:logout(Authority, Handle)),
        receive logout_user_verified -> ok after 0 -> error(user_not_verified) end,
        receive logout_used_fresh_token -> ok after 0 -> error(fresh_token_not_used) end,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle))
    end).

near_expiry_logout_refresh_failure_stays_revoked_test() ->
    with_authority(handler(fun(_) -> response(503, #{}) end, 204), #{}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:logout(Authority, Handle)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle))
    end).

invalid_refresh_and_outage_test() ->
    lists:foreach(fun({Status, Expected}) ->
        with_authority(handler(fun(_) -> response(Status, #{}) end, 204), #{}, fun(Authority) ->
            {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
            ?assertEqual({error, Expected}, zev_supabase_sessions:context(Authority, Handle)),
            ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle))
        end)
    end, [{401, unauthorized}, {503, unavailable}]).

refresh_user_mismatch_test() ->
    Base = handler(fun(_) -> response(200, tokens(~"different-user", ~"rotated-refresh", 3600)) end, 204),
    Handler = fun(Request) ->
        case binary:match(Request, ~"Bearer different-user") of
            nomatch -> Base(Request);
            _ -> response(200, #{~"id" => ~"123e4567-e89b-12d3-a456-426614174001"})
        end
    end,
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:context(Authority, Handle)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle))
    end).

bounded_abandoned_handles_and_expiry_test() ->
    with_authority(handler(fun(_) -> error(unexpected_refresh) end, 204),
        #{max_sessions => 1, idle_timeout_ms => 80, cleanup_interval_ms => 10}, fun(Authority) ->
            {ok, Handle, ?USER} = login(Authority, ~"fresh@example.test"),
            ?assertEqual({error, unavailable}, login(Authority, ~"fresh@example.test")),
            timer:sleep(100),
            ?assertEqual({error, unauthorized}, zev_supabase_sessions:context(Authority, Handle)),
            ?assertMatch({ok, _, ?USER}, login(Authority, ~"fresh@example.test"))
        end).

restart_and_status_redaction_test() ->
    zev_supabase_test_tls:with_server(handler(fun(_) -> error(unexpected_refresh) end, 204), fun(Client) ->
        {ok, Authority} = zev_supabase_sessions:start_link(#{client => Client}),
        {ok, Handle, ?USER} = login(Authority, ~"fresh@example.test"),
        Status = iolist_to_binary(io_lib:format("~p", [sys:get_status(Authority)])),
        ?assertEqual(nomatch, binary:match(Status, ~"initial-access")),
        ?assertEqual(nomatch, binary:match(Status, ~"initial-refresh")),
        ?assertEqual(nomatch, binary:match(Status, Handle)),
        unlink(Authority), Monitor = monitor(process, Authority), exit(Authority, kill),
        receive {'DOWN', Monitor, process, Authority, killed} -> ok after 1000 -> error(not_stopped) end,
        ?assertEqual({error, unavailable}, zev_supabase_sessions:context(Authority, Handle)),
        {ok, Restarted} = zev_supabase_sessions:start_link(#{client => Client}),
        try ?assertEqual({error, unauthorized}, zev_supabase_sessions:context(Restarted, Handle))
        after gen_server:stop(Restarted) end
    end).

expired_queued_login_test() ->
    with_authority(handler(fun(_) -> error(unexpected_refresh) end, 204), #{}, fun(Authority) ->
        ?assertEqual({error, unavailable}, gen_server:call(Authority,
            {request, erlang:monotonic_time(millisecond) - 1,
                {establish, ~"fresh@example.test", ~"private-password"}})),
        ?assertEqual(0, map_size(maps:get(rows, sys:get_state(Authority))))
    end).

waiter_deadline_preserves_shared_refresh_test() ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(200, tokens(~"new-access", ~"new-refresh", 3600)) end
    end, 204),
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        async(short, fun() -> gen_server:call(Authority,
            {request, erlang:monotonic_time(millisecond) + 300, {access, Handle}}) end),
        Worker = receive {refresh_started, Pid} -> Pid after 1000 -> error(no_refresh) end,
        async(long, fun() -> zev_supabase_sessions:access(Authority, Handle) end),
        await_waiters(Authority, 2, 100),
        ?assertEqual({error, unavailable}, result(short)),
        await_waiters(Authority, 1, 100),
        Worker ! release,
        ?assertEqual({ok, ?USER, ~"new-access"}, result(long)),
        ?assertEqual({ok, ?USER, ~"new-access"}, zev_supabase_sessions:access(Authority, Handle))
    end).

worker_exit_and_waiter_limit_test() ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(503, #{}) end
    end, 204),
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        async(first, fun() -> zev_supabase_sessions:access(Authority, Handle) end),
        Worker = receive {refresh_started, Pid} -> Pid after 1000 -> error(no_refresh) end,
        [async(N, fun() -> zev_supabase_sessions:access(Authority, Handle) end) || N <- lists:seq(2, 100)],
        await_waiters(Authority, 100, 200),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:access(Authority, Handle)),
        [#{pid := Job}] = maps:values(maps:get(jobs, sys:get_state(Authority))),
        exit(Job, kill),
        [?assertEqual({error, unavailable}, result(N)) || N <- [first | lists:seq(2, 100)]],
        Worker ! release,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle)),
        ?assertMatch({ok, _, ?USER}, login(Authority, ~"fresh@example.test"))
    end).

refresh_deadline_discards_late_tokens_test() ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(200, tokens(~"late-access", ~"late-refresh", 3600)) end
    end, 204),
    with_authority(Handler, #{refresh_timeout_ms => 200}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        async(deadline, fun() -> gen_server:call(Authority,
            {request, erlang:monotonic_time(millisecond) + 200, {context, Handle}}) end),
        Worker = receive {refresh_started, Pid} -> Pid after 1000 -> error(refresh_not_started) end,
        ?assertEqual({error, unavailable}, result(deadline)),
        Worker ! release,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle)),
        ?assertEqual(0, map_size(maps:get(jobs, sys:get_state(Authority))))
    end).

buffered_refresh_completion_after_revoke_test() ->
    buffered_refresh_completion(revoke).

buffered_refresh_completion_after_deadline_test() ->
    buffered_refresh_completion(deadline).

buffered_refresh_completion(First) ->
    Parent = self(),
    Handler = handler(fun(_) ->
        Parent ! {refresh_started, self()},
        receive release -> response(200, tokens(~"late-access", ~"late-refresh", 3600)) end
    end, 204),
    with_authority(Handler, #{refresh_timeout_ms => case First of deadline -> 500; revoke -> 5000 end}, fun(Authority) ->
        {ok, Handle, ?USER} = login(Authority, ~"expiring@example.test"),
        {ok, Other, ?USER} = login(Authority, ~"fresh@example.test"),
        Lifetime = case First of revoke -> 5000; deadline -> 500 end,
        async(buffered_access, fun() -> gen_server:call(Authority,
            {request, erlang:monotonic_time(millisecond) + Lifetime, {access, Handle}}) end),
        Worker = receive {refresh_started, Pid} -> Pid after 1000 -> error(refresh_not_started) end,
        ok = sys:suspend(Authority),
        try
            %% Queue cancellation first, then let the real provider worker finish.
            %% Releasing it after cancellation alone can merely kill the worker
            %% before it sends a result, leaving this mailbox race unexercised.
            case First of
                revoke ->
                    async(buffered_revoke, fun() -> zev_supabase_sessions:revoke(Authority, Handle) end),
                    await_message(Authority, {revoke, Handle}, 200);
                deadline ->
                    await_message(Authority, deadline, 200)
            end,
            Worker ! release,
            await_message(Authority, complete, 200)
        after sys:resume(Authority) end,
        Expected = case First of
            revoke -> ?assertEqual(ok, result(buffered_revoke)), unauthorized;
            deadline -> unavailable
        end,
        ?assertEqual({error, Expected}, result(buffered_access)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Handle)),
        ?assertEqual({ok, ?USER, ~"initial-access"}, zev_supabase_sessions:access(Authority, Other))
    end).

await_message(_, _, 0) -> error(message_not_queued);
await_message(Authority, Kind, Attempts) ->
    %% The authority is sensitive, so process_info hides even its own mailbox.
    %% A system callback can selectively receive and requeue the expected
    %% message without relaxing that flag or letting the server process it.
    Parent = self(), Ref = make_ref(),
    _ = sys:replace_state(Authority, fun(State) ->
        Parent ! {Ref, requeue_message(Kind)}, State
    end),
    Queued = receive {Ref, Found} -> Found end,
    case Queued of
        true -> ok;
        false -> timer:sleep(5), await_message(Authority, Kind, Attempts - 1)
    end.

requeue_message({revoke, Handle}) -> receive
    Message = {'$gen_call', _, {request, _, {revoke, Handle}}} -> self() ! Message, true
after 0 -> false end;
requeue_message(deadline) -> receive
    Message = {deadline, _} -> self() ! Message, true
after 0 -> false end;
requeue_message(complete) -> receive
    Message = {complete, _, {ok, _, ?USER}} -> self() ! Message, true
after 0 -> false end.

login(Authority, Email) -> zev_supabase_sessions:establish(Authority, Email, ~"private-password").
with_authority(Handler, Options, Test) ->
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        {ok, Authority} = zev_supabase_sessions:start_link(Options#{client => Client}),
        try Test(Authority) after gen_server:stop(Authority) end
    end).

handler(Refresh, LogoutStatus) -> fun(Request) ->
    case Request of
        <<"GET /auth/v1/user ", _/binary>> -> response(200, #{~"id" => ?USER});
        <<"GET /rest/v1/todos ", _/binary>> ->
            {match, [Token]} = re:run(Request, ~S/Authorization: Bearer ([^\r]+)/,
                [{capture, [1], binary}]),
            response(200, #{~"token" => Token});
        _ -> route(Request, Refresh, LogoutStatus)
    end
end.
assert_context(Context, Token) ->
    ?assertEqual(?USER, zev_supabase_context:user_id(Context)),
    ?assertEqual(?USER, zev_supabase_context:owner_id(Context)),
    ?assertEqual(nomatch, binary:match(iolist_to_binary(io_lib:format("~p", [Context])), Token)),
    ?assertEqual({ok, 200, #{~"token" => Token}}, zev_supabase_context:request(Context,
        get, ~"/rest/v1/todos", [], undefined)).
route(Request, Refresh, LogoutStatus) ->
    case binary:match(Request, ~"grant_type=refresh_token") of
        nomatch ->
            case binary:match(Request, ~"/auth/v1/logout") of
                nomatch ->
                    Seconds = case binary:match(Request, ~"fresh@example.test") of nomatch -> 10; _ -> 3600 end,
                    response(200, tokens(~"initial-access", ~"initial-refresh", Seconds));
                _ -> response(LogoutStatus, #{})
            end;
        _ -> Refresh(Request)
    end.
tokens(Access, Refresh, Seconds) -> #{~"access_token" => Access, ~"refresh_token" => Refresh,
    ~"expires_at" => erlang:system_time(second) + Seconds}.
response(Status, Body) ->
    Encoded = iolist_to_binary(json:encode(Body)),
    iolist_to_binary([~"HTTP/1.1 ", integer_to_binary(Status), ~" Test\r\nContent-Type: application/json\r\nContent-Length: ",
        integer_to_binary(byte_size(Encoded)), ~"\r\nConnection: close\r\n\r\n", Encoded]).
async(Tag, Fun) -> Parent = self(), spawn(fun() -> Parent ! {result, Tag, Fun()} end).
result(Tag) -> receive {result, Tag, Value} -> Value after 3000 -> error({missing_result, Tag}) end.
await_waiters(_, _, 0) -> error(waiters_not_registered);
await_waiters(Authority, Count, Attempts) ->
    Jobs = maps:values(maps:get(jobs, sys:get_state(Authority))),
    case lists:any(fun(#{waiters := Waiters}) -> length(Waiters) =:= Count end, Jobs) of
        true -> ok;
        false -> timer:sleep(5), await_waiters(Authority, Count, Attempts - 1)
    end.
