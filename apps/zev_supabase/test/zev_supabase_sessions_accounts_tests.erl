-module(zev_supabase_sessions_accounts_tests).
-include_lib("eunit/include/eunit.hrl").

-define(USER, ~"123e4567-e89b-12d3-a456-426614174000").
-define(REDIRECT, ~"https://application.example.test/auth/confirm").

signup_pkce_one_time_and_checked_identity_test() ->
    Parent = self(),
    with_authority(handler(Parent, 200), #{}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:sign_up(Authority, ~"ada@example.test", ~"private-password", ?REDIRECT),
        Challenge = receive {challenge, signup, Value} -> Value after 1000 -> error(no_challenge) end,
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Flow)),
        {ok, signup, Handle, ?USER} = zev_supabase_sessions:confirm(Authority, Flow, ~"signup-code"),
        Verifier = receive {exchanged, Value2} -> Value2 after 1000 -> error(no_verifier) end,
        ?assertEqual(Challenge, base64url(crypto:hash(sha256, Verifier))),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:confirm(Authority, Flow, ~"signup-code")),
        ?assertMatch({ok, ?USER, _}, zev_supabase_sessions:access(Authority, Handle)),
        Printed = iolist_to_binary(io_lib:format("~p", [sys:get_status(Authority)])),
        ?assertEqual(nomatch, binary:match(Printed, Verifier)),
        ?assertEqual(nomatch, binary:match(Printed, ~"recovery-access"))
    end).

recovery_never_authorizes_and_reset_invalidates_logins_test() ->
    Parent = self(),
    with_authority(handler(Parent, 200), #{}, fun(Authority) ->
        {ok, Login, ?USER} = zev_supabase_sessions:establish(Authority, ~"ada@example.test", ~"private-password"),
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        {ok, recovery, Recovery} = zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code"),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Recovery)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:context(Authority, Recovery)),
        ?assertEqual(ok, zev_supabase_sessions:reset_password(Authority, Recovery, ~"new-private-password")),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Login)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"another-password")),
        receive password_updated -> ok after 0 -> error(not_updated) end
    end).

reset_rejection_keeps_original_recovery_expiry_test() ->
    Parent = self(),
    with_authority(handler(Parent, 422), #{}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        {ok, recovery, Recovery} = zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code"),
        Original = maps:get(deadline, maps:get(Recovery, maps:get(recoveries, sys:get_state(Authority)))),
        ?assertEqual({error, rejected}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"weak-password")),
        Retained = maps:get(deadline, maps:get(Recovery, maps:get(recoveries, sys:get_state(Authority)))),
        ?assertEqual(Original, Retained),
        ?assertEqual({error, rejected}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"still-weak")),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"third")),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"fourth")),
        ?assertNot(is_map_key(Recovery, maps:get(recoveries, sys:get_state(Authority))))
    end).

uncertain_reset_consumes_recovery_test() ->
    Parent = self(),
    with_authority(handler(Parent, 503), #{}, fun(Authority) ->
        {ok, Login, ?USER} = zev_supabase_sessions:establish(Authority, ~"ada@example.test", ~"private-password"),
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        {ok, recovery, Recovery} = zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code"),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"new-password")),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"new-password")),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, Login))
    end).

flow_consumed_before_uncertain_exchange_and_expiry_test() ->
    Parent = self(), Base = handler(Parent, 200),
    Handler = fun(Request) -> case binary:match(Request, ~"grant_type=pkce") of
        nomatch -> Base(Request);
        _ -> Parent ! attempted_exchange, response(503, #{})
    end end,
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code")),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code")),
        receive attempted_exchange -> ok after 0 -> error(not_exchanged) end,
        receive attempted_exchange -> error(replayed_exchange) after 0 -> ok end,
        {ok, Expired} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        sys:replace_state(Authority, fun(#{flows := Flows} = State) ->
            Row = maps:get(Expired, Flows), State#{flows => Flows#{Expired => Row#{deadline => 0}}} end),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:confirm(Authority, Expired, ~"recovery-code")),
        receive attempted_exchange -> error(expired_flow_exchanged) after 0 -> ok end
    end).

reset_isolates_only_the_verified_account_test() ->
    Parent = self(), Base = handler(Parent, 200),
    Handler = fun(Request) -> case Request of
        <<"PUT /auth/v1/user ", _/binary>> ->
            Parent ! {update_started, self()},
            receive release -> response(200, #{~"id" => ?USER}) end;
        <<"GET /auth/v1/user ", _/binary>> ->
            case binary:match(Request, ~"Bearer other-access") of
                nomatch -> Base(Request);
                _ -> response(200, #{~"id" => ~"123e4567-e89b-12d3-a456-426614174001"})
            end;
        <<"POST /auth/v1/token", _/binary>> ->
            case binary:match(Request, ~"other@example.test") of
                nomatch -> case binary:match(Request, ~"pending@example.test") of
                    nomatch -> Base(Request);
                    _ -> Parent ! {login_started, self()},
                        receive release -> response(200, tokens()) end
                end;
                _ -> timer:sleep(100), response(200, (tokens())#{~"access_token" => ~"other-access"})
            end;
        _ -> Base(Request)
    end end,
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        {ok, recovery, Recovery} = zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code"),
        {ok, Pending} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        {ok, Signup} = zev_supabase_sessions:sign_up(Authority, ~"ada@example.test", ~"secret", ?REDIRECT),
        async(login, fun() -> zev_supabase_sessions:establish(Authority, ~"pending@example.test", ~"old-password") end),
        LoginWorker = receive {login_started, Pid1} -> Pid1 after 1000 -> error(no_login) end,
        async(reset, fun() -> zev_supabase_sessions:reset_password(Authority, Recovery, ~"new-password") end),
        UpdateWorker = receive {update_started, Pid2} -> Pid2 after 1000 -> error(no_update) end,
        {ok, Other, OtherUser} = zev_supabase_sessions:establish(Authority, ~"other@example.test", ~"password"),
        ?assertNotEqual(?USER, OtherUser),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:confirm(Authority, Signup, ~"signup-code")),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:confirm(Authority, Pending, ~"recovery-code")),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:establish(Authority, ~"ada@example.test", ~"old-password")),
        UpdateWorker ! release,
        ?assertEqual(ok, result(reset)),
        LoginWorker ! release,
        ?assertEqual({error, unavailable}, result(login)),
        ?assertMatch({ok, OtherUser, _}, zev_supabase_sessions:access(Authority, Other)),
        ?assertEqual(1, map_size(maps:get(rows, sys:get_state(Authority))))
    end).

revoke_retires_flow_and_restricted_recovery_test() ->
    Parent = self(),
    with_authority(handler(Parent, 200), #{}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        ?assertEqual(ok, zev_supabase_sessions:revoke(Authority, Flow)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code")),
        {ok, NextFlow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        {ok, recovery, Recovery} = zev_supabase_sessions:confirm(Authority, NextFlow, ~"recovery-code"),
        ?assertEqual(ok, zev_supabase_sessions:revoke(Authority, Recovery)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"new-password"))
    end).

revoke_cancels_inflight_confirmation_and_prevents_late_install_test() ->
    Parent = self(), Base = handler(Parent, 200),
    Handler = fun(Request) -> case binary:match(Request, ~"grant_type=pkce") of
        nomatch -> Base(Request);
        _ -> Parent ! {exchange_started, self()}, receive release -> response(200, tokens()) end
    end end,
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        async(confirm, fun() -> zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code") end),
        Worker = receive {exchange_started, Pid} -> Pid after 1000 -> error(no_exchange) end,
        ?assertEqual(ok, zev_supabase_sessions:revoke(Authority, Flow)),
        ?assertEqual({error, unauthorized}, result(confirm)),
        Worker ! release,
        ?assertEqual(0, map_size(maps:get(recoveries, sys:get_state(Authority)))),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code"))
    end).

revoke_during_reset_prevents_rejected_recovery_restoration_test() ->
    Parent = self(), Base = handler(Parent, 200),
    Handler = fun(Request) -> case Request of
        <<"PUT /auth/v1/user ", _/binary>> ->
            Parent ! {update_started, self()}, receive release -> response(422, #{}) end;
        _ -> Base(Request)
    end end,
    with_authority(Handler, #{}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        {ok, recovery, Recovery} = zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code"),
        async(reset, fun() -> zev_supabase_sessions:reset_password(Authority, Recovery, ~"weak-password") end),
        Worker = receive {update_started, Pid} -> Pid after 1000 -> error(no_update) end,
        ?assertEqual(ok, zev_supabase_sessions:revoke(Authority, Recovery)),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:establish(Authority, ~"ada@example.test", ~"password")),
        Worker ! release,
        ?assertEqual({error, unauthorized}, result(reset)),
        ?assertEqual({error, unauthorized}, zev_supabase_sessions:reset_password(Authority, Recovery, ~"better-password"))
    end).

pending_flows_reserve_login_capacity_test() ->
    with_authority(handler(self(), 200), #{max_sessions => 2}, fun(Authority) ->
        {ok, _} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT)),
        ?assertMatch({ok, _, ?USER}, zev_supabase_sessions:establish(Authority, ~"ada@example.test", ~"secret"))
    end).

bounded_flows_and_restart_test() ->
    Parent = self(),
    with_authority(handler(Parent, 200), #{max_sessions => 1}, fun(Authority) ->
        {ok, Flow} = zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:recover(Authority, ~"ada@example.test", ?REDIRECT)),
        gen_server:stop(Authority),
        ?assertEqual({error, unavailable}, zev_supabase_sessions:confirm(Authority, Flow, ~"recovery-code"))
    end).

with_authority(Handler, Options, Test) -> zev_supabase_test_tls:with_server(Handler, fun(Client) ->
    {ok, Authority} = zev_supabase_sessions:start_link(Options#{client => Client}),
    try Test(Authority) after case is_process_alive(Authority) of true -> gen_server:stop(Authority); false -> ok end end
end).
handler(Parent, PasswordStatus) -> fun(Request) -> case Request of
    <<"POST /auth/v1/signup", _/binary>> ->
        Parent ! {challenge, signup, maps:get(~"code_challenge", body(Request))}, response(200, #{~"id" => ?USER});
    <<"POST /auth/v1/recover", _/binary>> ->
        Parent ! {challenge, recovery, maps:get(~"code_challenge", body(Request))}, response(200, #{});
    <<"GET /auth/v1/user ", _/binary>> -> response(200, #{~"id" => ?USER});
    <<"PUT /auth/v1/user ", _/binary>> -> Parent ! password_updated, response(PasswordStatus, #{~"id" => ?USER});
    <<"POST /auth/v1/logout", _/binary>> -> response(204, #{});
    _ ->
        case binary:match(Request, ~"grant_type=pkce") of
            nomatch -> ok;
            _ -> Parent ! {exchanged, maps:get(~"code_verifier", body(Request))}
        end,
        response(200, tokens())
end end.
body(Request) -> [_, Body] = binary:split(Request, ~"\r\n\r\n"), json:decode(Body).
tokens() -> #{~"access_token" => ~"recovery-access", ~"refresh_token" => ~"recovery-refresh",
    ~"expires_at" => erlang:system_time(second) + 3600}.
response(Status, Body) -> zev_supabase_test_tls:reply(Status, Body).
base64url(Bytes) -> binary:replace(binary:replace(binary:replace(base64:encode(Bytes), ~"+", ~"-", [global]),
    ~"/", ~"_", [global]), ~"=", <<>>, [global]).
async(Tag, Fun) -> Parent = self(), spawn(fun() -> Parent ! {result, Tag, Fun()} end).
result(Tag) -> receive {result, Tag, Value} -> Value after 3000 -> error({missing_result, Tag}) end.
