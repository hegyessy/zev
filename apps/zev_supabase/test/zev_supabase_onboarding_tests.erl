-module(zev_supabase_onboarding_tests).
-include_lib("eunit/include/eunit.hrl").

challenge() -> binary:copy(~"a", 43).
redirect() -> ~"https://app.test/auth/callback".
user() -> ~"00000000-0000-0000-0000-000000000001".

wire_contract_test() ->
    Parent = self(),
    Handler = fun(Request) ->
        Parent ! {wire, Request},
        Body = case Request of
            <<"POST /auth/v1/token?grant_type=pkce ", _/binary>> ->
                #{~"access_token" => ~"private.jwt", ~"refresh_token" => ~"private.refresh", ~"expires_in" => 3600};
            <<"POST /auth/v1/recover?", _/binary>> -> #{};
            _ -> #{~"id" => user()}
        end,
        zev_supabase_test_tls:reply(200, Body)
    end,
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        ?assertEqual(ok, zev_supabase_auth:sign_up(Client, ~"alice@example.test", ~"private.password",
            redirect(), challenge())),
        Signup = wire(),
        ?assertMatch(<<"POST /auth/v1/signup?redirect_to=https%3A%2F%2Fapp.test%2Fauth%2Fcallback ", _/binary>>, Signup),
        ?assertEqual(#{~"email" => ~"alice@example.test", ~"password" => ~"private.password",
            ~"code_challenge" => challenge(), ~"code_challenge_method" => ~"s256"}, body(Signup)),
        ?assertEqual(nomatch, binary:match(Signup, ~"Authorization:")),
        ?assertEqual(ok, zev_supabase_auth:recover(Client, ~"alice@example.test", redirect(), challenge())),
        ?assertEqual(#{~"email" => ~"alice@example.test", ~"code_challenge" => challenge(),
            ~"code_challenge_method" => ~"s256"}, body(wire())),
        ?assertMatch({ok, #{~"access_token" := ~"private.jwt", ~"expires_at" := _}},
            zev_supabase_auth:exchange_code(Client, ~"private.code", challenge())),
        ?assertEqual(#{~"auth_code" => ~"private.code", ~"code_verifier" => challenge()}, body(wire())),
        ?assertEqual(ok, zev_supabase_auth:update_password(Client, ~"private.jwt", ~"new.private.password")),
        Update = wire(),
        ?assertMatch(<<"PUT /auth/v1/user ", _/binary>>, Update),
        ?assertNotEqual(nomatch, binary:match(Update, ~"Authorization: Bearer private.jwt\r\n")),
        ?assertEqual(#{~"password" => ~"new.private.password"}, body(Update))
    end).

safe_errors_test() ->
    [zev_supabase_test_tls:with_server(fun(_) -> zev_supabase_test_tls:reply(Status,
        #{~"message" => ~"private code password email provider details"}) end, fun(Client) ->
        ?assertEqual({error, Expected}, zev_supabase_auth:sign_up(Client, ~"alice@example.test", ~"password",
            redirect(), challenge())),
        ?assertEqual({error, Expected}, zev_supabase_auth:recover(Client, ~"alice@example.test", redirect(), challenge())),
        PasswordError = case Status of 401 -> unauthorized; 403 -> unauthorized; _ -> Expected end,
        ?assertEqual({error, PasswordError}, zev_supabase_auth:update_password(Client, ~"private.jwt", ~"password"))
    end) || {Status, Expected} <- [{400, rejected}, {401, rejected}, {403, rejected},
        {422, rejected}, {429, unavailable}, {500, unavailable}]],
    zev_supabase_test_tls:with_server(fun(_) -> zev_supabase_test_tls:reply(200, #{}) end, fun(Client) ->
        ?assertEqual({error, unavailable}, zev_supabase_auth:sign_up(Client, ~"email", ~"password", redirect(), challenge())),
        ?assertEqual({error, invalid_response}, zev_supabase_auth:exchange_code(Client, ~"code", challenge())),
        ?assertEqual({error, unavailable}, zev_supabase_auth:update_password(Client, ~"jwt", ~"password"))
    end).

input_boundary_test() ->
    Client = zev_supabase:new(#{url => ~"https://localhost:1", key => ~"sb_publishable_synthetic", timeout => 50}),
    [?assertEqual({error, rejected}, zev_supabase_auth:sign_up(Client, ~"email", ~"password", Bad, challenge())) || Bad <-
        [~"/relative", ~"https://user:password@app.test/auth/callback", ~"https://app.test/auth/callback#secret",
         ~"https://app.test/auth/callback?next=bad", <<"https://app.test/auth/callback\r\n">>]],
    ?assertEqual({error, rejected}, zev_supabase_auth:recover(Client, <<>>, redirect(), challenge())),
    ?assertEqual({error, rejected}, zev_supabase_auth:recover(Client, ~"email", redirect(), ~"short")),
    ?assertEqual({error, unauthorized}, zev_supabase_auth:exchange_code(Client, <<>>, challenge())),
    ?assertEqual({error, unauthorized}, zev_supabase_auth:exchange_code(Client, ~"code", binary:copy(~"a", 129))),
    ?assertEqual({error, unauthorized}, zev_supabase_auth:exchange_code(Client, ~"code", <<(challenge())/binary, "\n">>)),
    ?assertEqual({error, rejected}, zev_supabase_auth:update_password(Client, ~"jwt", <<>>)).

wire() -> receive {wire, Request} -> Request after 1000 -> error(missing_auth_request) end.
body(Request) -> [_, Body] = binary:split(Request, ~"\r\n\r\n"), json:decode(Body).
