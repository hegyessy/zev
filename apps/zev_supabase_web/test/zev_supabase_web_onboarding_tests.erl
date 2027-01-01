-module(zev_supabase_web_onboarding_tests).
-include_lib("eunit/include/eunit.hrl").
-export([provider/2]).

configuration_test() ->
    Client = zev_supabase:new(#{url => ~"https://localhost:1", key => ~"sb_publishable_synthetic"}),
    Base = #{client => Client, authority => onboarding_authority},
    Connection = zev_supabase_web:new(Base#{callback_url => callback(),
        authority_options => #{idle_timeout_ms => 500}}),
    [#{start := {zev_supabase_sessions, start_link, [Settings]}}] = zev_supabase_web:children(Connection),
    ?assertEqual(500, maps:get(idle_timeout_ms, Settings)),
    [?assertError({invalid_option, supabase_web, callback_url, expected_callback_url},
        zev_supabase_web:new(Base#{callback_url => Bad})) || Bad <-
        [~"/auth/callback", ~"http://app.test/auth/callback", ~"https://user:pass@app.test/auth/callback",
         ~"https://app.test/auth/callback#token", ~"https://app.test/auth/callback?next=bad",
         <<"https://app.test/auth/callback\r\n">>]],
    [?assertError({invalid_option, supabase_web, authority_options, reserved_keys},
        zev_supabase_web:new(Base#{authority_options => Bad})) || Bad <-
        [#{client => Client}, #{name => another}]],
    ?assertError({invalid_option, supabase_web, authority_options, expected_map},
        zev_supabase_web:new(Base#{authority_options => []})),
    _ = zev_supabase_web:new(Base#{callback_url => ~"http://127.0.0.1:8080/auth/callback"}),
    Ctx = context(Connection),
    ?assertError(supabase_callback_origin_mismatch,
        zev_supabase_web:recover(~"alice@example.test", Ctx#{zev_session => #{config => #{origin => ~"https://another.test"}}})),
    ?assertError(session_middleware_required, zev_supabase_web:recover(~"alice@example.test", #{})),
    ?assertError(supabase_callback_url_required,
        zev_supabase_web:recover(~"alice@example.test", context(zev_supabase_web:new(Base)))),
    Secret = zev_supabase:new(#{url => ~"https://localhost:1", key => ~"sb_secret_synthetic"}),
    Local = zev_supabase_web:new(#{client => Secret, verify => fun(_, _) -> error end}),
    ?assertError(supabase_provider_accounts_required, zev_supabase_web:recover(~"alice@example.test", context(Local))),
    Headers = maps:get(headers, zev_supabase_web:account_response(zev_http:redirect(~"/login"))),
    ?assertEqual(~"no-store", maps:get(~"cache-control", Headers)),
    ?assertEqual(~"no-referrer", maps:get(~"referrer-policy", Headers)),
    {render, #{}, #{headers := FormHeaders}} = zev_supabase_web:account_response({render, #{}}),
    ?assertEqual(~"no-store", maps:get(~"cache-control", FormHeaders)),
    ?assertEqual(~"same-origin", maps:get(~"referrer-policy", FormHeaders)).

%% The callback URL and the session origin may each write the scheme's default
%% port or leave it out: all four pairs name one origin. No authority runs
%% here, so a request that passes the origin check finds the provider unavailable.
default_port_callback_test() ->
    Client = zev_supabase:new(#{url => ~"https://localhost:1", key => ~"sb_publishable_synthetic"}),
    {ok, Store} = zev_session_memory:start_link(#{}),
    Recover = fun(Callback, Origin) ->
        Connection = zev_supabase_web:new(#{client => Client, authority => onboarding_authority,
            callback_url => Callback}),
        Session = zev_session:middleware(#{store => {zev_session_memory, Store},
            namespace => ~"onboarding", origin => Origin}),
        Parent = self(),
        Pipeline = zev_http:pipeline([Session, zev_supabase_web:middleware(Connection)], fun(Ctx) ->
            Parent ! {recovered, zev_supabase_web:recover(~"alice@example.test", Ctx)},
            zev_http:text(~"ok")
        end),
        Pipeline(#{request => #{method => ~"GET", headers => #{}, body => <<>>,
            query_string => <<>>}, state => #{}}),
        receive {recovered, Result} -> Result after 1000 -> error(missing_result) end
    end,
    try
        [?assertEqual({Callback, Origin, {error, unavailable}}, {Callback, Origin, Recover(Callback, Origin)}) ||
            Callback <- [~"https://app.test:443/auth/callback", callback()],
            Origin <- [~"https://app.test:443", ~"https://app.test"]],
        ?assertError(supabase_callback_origin_mismatch,
            Recover(~"https://app.test:8443/auth/callback", ~"https://app.test:443"))
    after gen_server:stop(Store) end.

context(Connection) -> #{zev_supabase => Connection, zev_session => #{config => #{origin => ~"https://app.test"}}}.
callback() -> ~"https://app.test/auth/callback".

browser_onboarding_test() ->
    Table = ets:new(onboarding_provider, [public]),
    try zev_supabase_web_test_tls:with_server(fun(Request) -> provider(Table, Request) end, fun(Client) ->
        {ok, Authority} = zev_supabase_sessions:start_link(#{client => Client, name => onboarding_authority}),
        {ok, Store} = zev_session_memory:start_link(#{}),
        Connection = zev_supabase_web:new(#{client => Client, authority => onboarding_authority, callback_url => callback()}),
        try
            First = run(Store, Connection, <<>>, get, <<>>, [zev_csrf:middleware()], fun(Ctx) -> zev_http:text(zev_session:token(Ctx)) end),
            Cookie = cookie(First), Csrf = maps:get(body, First),
            Rejected = run(Store, Connection, Cookie, post, ~"csrf=invalid", [zev_csrf:middleware()], fun(_) -> error(csrf_handler_ran) end),
            ?assertEqual(403, maps:get(status, Rejected)),
            Signup = run(Store, Connection, Cookie, post, form(Csrf), [zev_csrf:middleware()], fun(Ctx) ->
                {ok, Data} = zev_supabase_web:sign_up(~"alice@example.test", ~"new.password", Ctx),
                ?assertEqual([supabase_flow], maps:keys(Data)),
                zev_session:renew(Data, zev_http:redirect(~"/check-email"))
            end),
            FlowCookie = cookie(Signup),
            ?assertNotEqual(Cookie, FlowCookie),
            ?assertEqual({error, unauthorized}, result(Store, Connection, <<>>, fun(Ctx) -> zev_supabase_web:confirm(~"signup.code", Ctx) end)),
            Signed = run(Store, Connection, FlowCookie, get, <<>>, [], fun(Ctx) ->
                {ok, signup, Data} = zev_supabase_web:confirm(~"signup.code", Ctx),
                ?assertEqual([supabase_handle], maps:keys(Data)),
                zev_supabase_web:account_response(zev_session:renew(Data, zev_http:redirect(~"/todos")))
            end),
            SignedCookie = cookie(Signed),
            ?assertNotEqual(FlowCookie, SignedCookie),
            ?assertEqual(~"no-referrer", maps:get(~"referrer-policy", maps:get(headers, Signed))),
            ?assertEqual(200, maps:get(status, run(Store, Connection, SignedCookie, get, <<>>, [zev_supabase_web:require()], fun(_) -> zev_http:text(~"private") end))),
            ?assertEqual({error, unauthorized}, result(Store, Connection, FlowCookie, fun(Ctx) -> zev_supabase_web:confirm(~"signup.code", Ctx) end)),
            ?assertEqual({error, unauthorized}, result(Store, Connection, SignedCookie, fun(Ctx) -> zev_supabase_web:reset_password(~"replacement", Ctx) end)),
            Recover = run(Store, Connection, SignedCookie, get, <<>>, [], fun(Ctx) ->
                {ok, Data} = zev_supabase_web:recover(~"alice@example.test", Ctx),
                zev_session:renew(Data, zev_http:redirect(~"/check-email"))
            end),
            Recovery = run(Store, Connection, cookie(Recover), get, <<>>, [], fun(Ctx) ->
                {ok, recovery, Data} = zev_supabase_web:confirm(~"recovery.code", Ctx),
                ?assertEqual([supabase_recovery], maps:keys(Data)),
                Printed = iolist_to_binary(io_lib:format("~tp", [Data])),
                ?assertEqual(nomatch, binary:match(Printed, ~"synthetic.private")),
                zev_session:renew(Data, zev_http:redirect(~"/reset-password"))
            end),
            RecoveryCookie = cookie(Recovery),
            ?assertEqual(303, maps:get(status, run(Store, Connection, RecoveryCookie, get, <<>>, [zev_supabase_web:require()], fun(_) -> error(recovery_private_handler_ran) end))),
            %% Protected-page denial above does not revoke the restricted handle.
            ResetForm = run(Store, Connection, RecoveryCookie, get, <<>>, [zev_csrf:middleware()], fun(Ctx) -> zev_http:text(zev_session:token(Ctx)) end),
            Reset = run(Store, Connection, RecoveryCookie, post, form(maps:get(body, ResetForm)), [zev_csrf:middleware()], fun(Ctx) ->
                ok = zev_supabase_web:reset_password(~"replacement.password", Ctx),
                zev_session:clear(zev_http:redirect(~"/login"))
            end),
            ?assertEqual(303, maps:get(status, Reset)),
            ?assertEqual([{password, ~"replacement.password"}], ets:lookup(Table, password)),
            ?assertEqual({error, unauthorized}, result(Store, Connection, RecoveryCookie, fun(Ctx) -> zev_supabase_web:reset_password(~"replacement.again", Ctx) end))
        after gen_server:stop(Store), gen_server:stop(Authority) end
    end)
    after ets:delete(Table) end.

result(Store, Connection, Cookie, Fun) ->
    Parent = self(),
    _ = run(Store, Connection, Cookie, get, <<>>, [], fun(Ctx) -> Parent ! {result, Fun(Ctx)}, zev_http:text(~"ok") end),
    receive {result, Result} -> Result after 1000 -> error(missing_result) end.
run(Store, Connection, Cookie, Method, Body, Extra, Handler) ->
    Session = zev_session:middleware(#{store => {zev_session_memory, Store}, namespace => ~"onboarding", origin => ~"https://app.test"}),
    Headers = #{~"cookie" => Cookie, ~"origin" => ~"https://app.test", ~"content-type" => ~"application/x-www-form-urlencoded"},
    Ctx = #{request => #{method => case Method of get -> ~"GET"; post -> ~"POST" end,
        headers => Headers, body => Body, query_string => <<>>}, state => #{}},
    (zev_http:pipeline([Session, zev_supabase_web:middleware(Connection) | Extra], Handler))(Ctx).
cookie(#{cookies := Cookies}) -> {Value, _} = maps:get(~"__Host-zev_onboarding", Cookies), <<"__Host-zev_onboarding=", Value/binary>>.
form(Csrf) -> <<"csrf=", Csrf/binary>>.

provider(Table, <<"POST /auth/v1/signup?", _/binary>> = Request) ->
    #{~"code_challenge" := Challenge} = body(Request), ets:insert(Table, {~"signup.code", Challenge}),
    reply(#{~"id" => user()});
provider(Table, <<"POST /auth/v1/recover?", _/binary>> = Request) ->
    #{~"code_challenge" := Challenge} = body(Request), ets:insert(Table, {~"recovery.code", Challenge}), reply(#{});
provider(Table, <<"POST /auth/v1/token?grant_type=pkce ", _/binary>> = Request) ->
    #{~"auth_code" := Code, ~"code_verifier" := Verifier} = body(Request),
    Expected = base64:encode(crypto:hash(sha256, Verifier), #{mode => urlsafe, padding => false}),
    case ets:take(Table, Code) of
        [{Code, Expected}] -> reply(#{~"access_token" => ~"synthetic.private.jwt", ~"refresh_token" => ~"synthetic.private.refresh", ~"expires_in" => 3600});
        _ -> zev_supabase_web_test_tls:reply(400, #{})
    end;
provider(_, <<"GET /auth/v1/user ", _/binary>>) -> reply(#{~"id" => user()});
provider(Table, <<"PUT /auth/v1/user ", _/binary>> = Request) ->
    #{~"password" := Password} = body(Request), ets:insert(Table, {password, Password}), reply(#{~"id" => user()});
provider(_, <<"POST /auth/v1/logout?scope=local ", _/binary>>) -> zev_supabase_web_test_tls:reply(204, #{}).
body(Request) -> [_, Body] = binary:split(Request, ~"\r\n\r\n"), json:decode(Body).
reply(Body) -> zev_supabase_web_test_tls:reply(200, Body).
user() -> ~"00000000-0000-0000-0000-000000000001".
