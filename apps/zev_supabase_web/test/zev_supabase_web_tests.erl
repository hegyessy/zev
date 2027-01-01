-module(zev_supabase_web_tests).
-include_lib("eunit/include/eunit.hrl").

client(Type) ->
    Key = case Type of publishable -> ~"sb_publishable_synthetic_web_key";
        secret -> ~"sb_secret_synthetic_web_key" end,
    zev_supabase:new(#{url => ~"https://localhost:1", key => Key, timeout => 100}).
local() -> zev_supabase_web:new(#{client => client(secret), verify => fun verify/2}).
provider() -> zev_supabase_web:new(#{client => client(publishable), authority => web_test_authority}).
verify(~"ada", ~"password") -> {ok, ~"ada"};
verify(_, _) -> error.
ctx() -> ctx(#{}).
ctx(Headers) -> #{request => #{method => ~"GET", headers => Headers}, state => #{}}.
private(Connection) -> (ctx())#{zev_supabase => Connection}.
no_handler(_) -> error(handler_must_not_run).

configuration_test() ->
    Secret = client(secret), Public = client(publishable),
    Cases = [
        {not_a_map, options, expected_map},
        {#{}, client, required},
        {#{client => Public}, authority, required},
        {#{client => Secret, authority => name}, client, expected_publishable_client},
        {#{client => Public, verify => fun verify/2}, client, expected_secret_client},
        {#{client => Public, authority => name, verify => fun verify/2}, authority, conflicts_with_verify},
        {#{client => Public, authority => self()}, authority, expected_authority},
        {#{client => Secret, verify => nope}, verify, {expected_function, 2}},
        {#{client => Secret, verify => fun verify/2, extra => value}, options, unknown_keys},
        {#{client => malformed, authority => name}, client, expected_client},
        {#{client => Secret, verify => fun verify/2, callback_url => ~"https://app.test/callback"},
            callback_url, requires_authority},
        {#{client => Secret, verify => fun verify/2, authority_options => #{}},
            authority_options, requires_authority}],
    [?assertError({invalid_option, supabase_web, Key, Reason}, zev_supabase_web:new(Bad))
        || {Bad, Key, Reason} <- Cases],
    ?assertEqual([], zev_supabase_web:children(local())),
    [#{start := {zev_supabase_sessions, start_link, [Options]}}] =
        zev_supabase_web:children(provider()),
    ?assertEqual(web_test_authority, maps:get(name, Options)),
    Printed = iolist_to_binary(io_lib:format("~tp", [local()])),
    ?assertEqual(nomatch, binary:match(Printed, ~"sb_secret_synthetic_web_key")),
    ?assertError(supabase_middleware_required,
        zev_supabase_web:sign_in(~"ada", ~"password", ctx())),
    Require = zev_supabase_web:require(),
    ?assertError(session_middleware_required, Require(private(local()), fun no_handler/1)),
    [?assertError({invalid_option, supabase_web, _, _}, zev_supabase_web:require(Bad)) || Bad <-
        [#{auth => cookie}, #{other => true}, #{login => ~"https://other.test"},
         #{login => ~"//other.test"}, #{login => <<"/login\r\ninvalid">>}]].

environment_test() ->
    Keys = ["SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEY", "SUPABASE_SECRET_KEY"],
    Saved = [{Name, os:getenv(Name)} || Name <- Keys],
    try
        [os:unsetenv(Name) || Name <- Keys],
        Env = #{~"SUPABASE_URL" => ~"https://localhost:1",
            ~"SUPABASE_PUBLISHABLE_KEY" => ~"sb_publishable_fallback",
            ~"SUPABASE_SECRET_KEY" => ~"sb_secret_fallback"},
        Provider = zev_supabase_web:from_env(#{env => Env, authority => web_test_authority}),
        ?assertEqual(1, length(zev_supabase_web:children(Provider))),
        ?assertEqual([], zev_supabase_web:children(
            zev_supabase_web:from_env(#{env => Env, verify => fun verify/2}))),
        ?assertError({invalid_environment, ~"SUPABASE_PUBLISHABLE_KEY", wrong_key_type},
            zev_supabase_web:from_env(#{env => Env#{~"SUPABASE_PUBLISHABLE_KEY" =>
                ~"sb_secret_wrong"}, authority => web_test_authority})),
        %% Host overrides win even if the fallback map has the wrong key type.
        true = os:putenv("SUPABASE_PUBLISHABLE_KEY", "sb_publishable_host"),
        _ = zev_supabase_web:from_env(#{env => Env#{~"SUPABASE_PUBLISHABLE_KEY" =>
            ~"sb_secret_wrong"}, authority => web_test_authority}),
        true = os:putenv("SUPABASE_URL", "invalid host URL"),
        ?assertError({invalid_option, supabase, url, expected_https_origin},
            zev_supabase_web:from_env(#{env => Env, authority => web_test_authority})),
        ?assertError({invalid_option, supabase_web, options, unknown_keys},
            zev_supabase_web:from_env(#{env => Env, authority => web_test_authority, client => client(publishable)}))
    after
        [case Value of false -> os:unsetenv(Name); _ -> os:putenv(Name, Value) end ||
            {Name, Value} <- Saved]
    end.

local_verifier_test() ->
    ?assertEqual({ok, #{local_user_id => ~"ada"}},
        zev_supabase_web:sign_in(~"ada", ~"password", private(local()))),
    ?assertEqual(error, zev_supabase_web:sign_in(~"ada", ~"wrong", private(local()))),
    [begin
        Connection = zev_supabase_web:new(#{client => client(secret), verify => Verify}),
        ?assertEqual({error, unavailable}, zev_supabase_web:sign_in(~"ada", ~"password", private(Connection)))
    end || Verify <- [fun(_, _) -> {error, unavailable} end,
        fun(_, _) -> error(~"password must never escape") end,
        fun(_, _) -> {ok, <<>>} end,
        fun(_, _) -> malformed end]].

local_session_lifecycle_test() -> with_store(fun(Store) ->
    Connection = local(),
    First = run(Store, Connection, <<>>, [], fun(Ctx) -> zev_session:ensure(zev_http:text(zev_session:token(Ctx))) end),
    Cookie = cookie(First), Csrf = maps:get(body, First),
    Login = run(Store, Connection, Cookie, [], fun(Ctx) ->
        {ok, Data} = zev_supabase_web:sign_in(~"ada", ~"password", Ctx),
        ?assertEqual(#{local_user_id => ~"ada"}, Data),
        zev_session:renew(Data, zev_http:redirect(~"/todos"))
    end),
    NewCookie = cookie(Login),
    ?assertNotEqual(Cookie, NewCookie),
    Protected = run(Store, Connection, NewCookie, [zev_supabase_web:require()], fun(Ctx) ->
        ?assertEqual(~"ada", maps:get(user_id, maps:get(state, Ctx))),
        Context = maps:get(supabase, Ctx),
        ?assertEqual(~"ada", zev_supabase_context:user_id(Context)),
        ?assertEqual(~"local:ada", zev_supabase_context:owner_id(Context)),
        ?assertEqual(undefined, zev_session:get(supabase_handle, Ctx)),
        ?assertNotEqual(Csrf, zev_session:token(Ctx)),
        Printed = iolist_to_binary(io_lib:format("~tp", [Ctx])),
        ?assertEqual(nomatch, binary:match(Printed, ~"sb_secret_synthetic_web_key")),
        zev_http:text(~"private")
    end),
    ?assertEqual(200, maps:get(status, Protected)),
    ?assertEqual(~"no-store", maps:get(~"cache-control", maps:get(headers, Protected))),
    ?assertEqual(303, maps:get(status, run(Store, Connection, Cookie,
        [zev_supabase_web:require()], fun no_handler/1))),
    Logout = run(Store, Connection, NewCookie, [],
        fun(Ctx) -> zev_supabase_web:sign_out(Ctx, zev_http:redirect(~"/login")) end),
    ?assertMatch(#{~"__Host-zev_web_test" := {<<>>, #{max_age := 0}}}, maps:get(cookies, Logout)),
    ?assertEqual(303, maps:get(status, run(Store, Connection, NewCookie,
        [zev_supabase_web:require()], fun no_handler/1)))
end).

rejected_session_is_cleared_test() -> with_store(fun(Store) ->
    Connection = local(),
    Bad = run(Store, Connection, <<>>, [], fun(_) ->
        zev_session:renew(#{local_user_id => 42}, zev_http:text(~"bad")) end),
    Response = run(Store, Connection, cookie(Bad), [zev_supabase_web:require(#{login => ~"/sign-in"})],
        fun no_handler/1),
    ?assertEqual(~"/sign-in", maps:get(~"location", maps:get(headers, Response))),
    ?assertMatch(#{~"__Host-zev_web_test" := {<<>>, #{max_age := 0}}}, maps:get(cookies, Response))
end).

provider_outage_and_logout_test() -> with_store(fun(Store) ->
    Connection = provider(),
    Anonymous = run(Store, Connection, <<>>, [],
        fun(Ctx) -> zev_supabase_web:sign_out(Ctx, zev_http:redirect(~"/login")) end),
    ?assertEqual(303, maps:get(status, Anonymous)),
    lists:foreach(fun(Key) ->
        Pending = run(Store, Connection, <<>>, [], fun(_) ->
            zev_session:renew(#{Key => ~"pending"}, zev_http:text(~"ok")) end),
        Failed = run(Store, Connection, cookie(Pending), [],
            fun(Ctx) -> zev_supabase_web:sign_out(Ctx, zev_http:redirect(~"/login")) end),
        ?assertEqual(503, maps:get(status, Failed)),
        ?assertMatch(#{~"__Host-zev_web_test" := {<<>>, #{max_age := 0}}}, maps:get(cookies, Failed))
    end, [supabase_recovery, supabase_flow]),
    Missing = run(Store, Connection, <<>>, [zev_supabase_web:require()], fun no_handler/1),
    ?assertEqual(303, maps:get(status, Missing)),
    ?assertEqual({error, unavailable}, zev_supabase_web:sign_in(~"ada", ~"password", private(Connection))),
    Login = run(Store, Connection, <<>>, [], fun(_) ->
        zev_session:renew(#{supabase_handle => ~"stale-handle"}, zev_http:text(~"ok")) end),
    Cookie = cookie(Login),
    Outage = run(Store, Connection, Cookie, [zev_supabase_web:require()], fun no_handler/1),
    ?assertEqual(503, maps:get(status, Outage)),
    ?assertNot(maps:is_key(cookies, Outage)),
    Logout = run(Store, Connection, Cookie, [],
        fun(Ctx) -> zev_supabase_web:sign_out(Ctx, zev_http:redirect(~"/login")) end),
    ?assertEqual(503, maps:get(status, Logout)),
    ?assertMatch(#{~"__Host-zev_web_test" := {<<>>, #{max_age := 0}}}, maps:get(cookies, Logout)),
    ?assertEqual(303, maps:get(status, run(Store, Connection, Cookie,
        [zev_supabase_web:require()], fun no_handler/1)))
end).

provider_tls_bridge_test() ->
    zev_supabase_web_test_tls:with_server(fun provider_request/1, fun(Client) ->
        {ok, Authority} = zev_supabase_sessions:start_link(#{client => Client, name => web_test_authority}),
        try with_store(fun(Store) ->
            Connection = zev_supabase_web:new(#{client => Client, authority => web_test_authority}),
            Login = run(Store, Connection, <<>>, [], fun(Ctx) ->
                {ok, Data} = zev_supabase_web:sign_in(~"ada", ~"password", Ctx),
                ?assertEqual([supabase_handle], maps:keys(Data)),
                Printed = iolist_to_binary(io_lib:format("~tp", [Data])),
                ?assertEqual(nomatch, binary:match(Printed, ~"synthetic.private.jwt")),
                ?assertEqual(nomatch, binary:match(Printed, ~"synthetic.refresh.token")),
                zev_session:renew(Data, zev_http:redirect(~"/todos"))
            end),
            Cookie = cookie(Login),
            Protected = run(Store, Connection, Cookie, [zev_supabase_web:require()], fun scoped_response/1),
            ?assertEqual(200, maps:get(status, Protected)),
            ?assertEqual(~"no-store", maps:get(~"cache-control", maps:get(headers, Protected))),
            ?assertEqual(error, zev_supabase_web:sign_in(~"ada", ~"wrong", private(Connection))),
            Rejected = run(Store, Connection, <<>>, [], fun(_) ->
                zev_session:renew(#{supabase_handle => ~"invalid-handle"}, zev_http:text(~"ok")) end),
            Denied = run(Store, Connection, cookie(Rejected), [zev_supabase_web:require()], fun no_handler/1),
            ?assertEqual(303, maps:get(status, Denied)),
            ?assertMatch(#{~"__Host-zev_web_test" := {<<>>, #{max_age := 0}}}, maps:get(cookies, Denied)),
            Logout = run(Store, Connection, Cookie, [],
                fun(Ctx) -> zev_supabase_web:sign_out(Ctx, zev_http:redirect(~"/login")) end),
            ?assertMatch(#{~"__Host-zev_web_test" := {<<>>, #{max_age := 0}}}, maps:get(cookies, Logout)),
            ?assertEqual(303, maps:get(status, run(Store, Connection, Cookie,
                [zev_supabase_web:require()], fun no_handler/1)))
        end)
        after gen_server:stop(Authority) end
    end).

bearer_budget_test() ->
    Parent = self(),
    Handler = fun(Request) ->
        Parent ! {checking, self()},
        receive release -> provider_request(Request) after 2000 -> error(no_release) end
    end,
    zev_supabase_web_test_tls:with_server(Handler, fun(Client) ->
        Base = #{client => Client, authority => web_test_authority},
        ?assertError({invalid_option, supabase_web, max_bearer_checks, expected_positive_integer},
            zev_supabase_web:new(Base#{max_bearer_checks => 0})),
        Connection = zev_supabase_web:new(Base#{max_bearer_checks => 1}),
        Check = fun() ->
            Pipeline = zev_http:pipeline([zev_supabase_web:middleware(Connection),
                zev_supabase_web:require(#{auth => bearer})], fun(_) -> zev_http:text(~"ok") end),
            Pipeline(ctx(#{~"authorization" => ~"Bearer synthetic.private.jwt"}))
        end,
        First = spawn(fun() -> Parent ! {checked, Check()} end),
        Worker = receive {checking, W} -> W after 1000 -> error(missing_check) end,
        ?assertMatch(#{status := 503, headers := #{~"cache-control" := ~"no-store"}}, Check()),
        Worker ! release,
        receive {checked, Answer} -> ?assertMatch(#{status := 200}, Answer) after 1500 -> error({missing, First}) end,
        spawn(fun() -> Parent ! {again, Check()} end),
        receive {checking, W2} -> W2 ! release after 1000 -> error(slot_not_released) end,
        receive {again, Retry} -> ?assertMatch(#{status := 200}, Retry) after 1500 -> error(missing_retry) end
    end).

bearer_tls_bridge_test() ->
    Parent = self(),
    Handler = fun(Request) ->
        case Request of
            <<"GET /auth/v1/user ", _/binary>> -> Parent ! checked_user;
            <<"GET /rest/v1/todos?", _/binary>> -> Parent ! scoped_data;
            _ -> ok
        end,
        provider_request(Request)
    end,
    zev_supabase_web_test_tls:with_server(Handler, fun(Client) ->
        Connection = zev_supabase_web:new(#{client => Client, authority => web_test_authority}),
        Pipeline = zev_http:pipeline([zev_supabase_web:middleware(Connection),
            zev_supabase_web:require(#{auth => bearer})], fun scoped_response/1),
        Response = Pipeline(ctx(#{~"authorization" => ~"bEaReR synthetic.private.jwt"})),
        ?assertEqual(200, maps:get(status, Response)),
        receive checked_user -> ok after 1000 -> error(identity_not_checked) end,
        receive scoped_data -> ok after 1000 -> error(data_not_scoped) end,
        Denied = zev_http:pipeline([zev_supabase_web:middleware(Connection),
            zev_supabase_web:require(#{auth => bearer})], fun no_handler/1),
        ?assertEqual(401, maps:get(status, Denied(ctx(#{~"authorization" => ~"Bearer rejected.jwt"})))),
        ?assertEqual(503, maps:get(status, Denied(ctx(#{~"authorization" => ~"Bearer malformed.jwt"}))))
    end).

scoped_response(Ctx) ->
    UserId = ~"00000000-0000-0000-0000-000000000001",
    ?assertEqual(UserId, maps:get(user_id, maps:get(state, Ctx))),
    Context = maps:get(supabase, Ctx),
    ?assertEqual(UserId, zev_supabase_context:user_id(Context)),
    ?assertEqual(UserId, zev_supabase_context:owner_id(Context)),
    %% Only the opaque scope receives the request auth. The fixture rejects any
    %% request missing this exact user's JWT or the publishable API key.
    {ok, 200, [#{~"title" := ~"Private todo"}]} = zev_supabase_context:request(Context, get,
        ~"/rest/v1/todos", [{~"owner_id", <<"eq.", UserId/binary>>}], undefined),
    Printed = iolist_to_binary(io_lib:format("~tp", [Context])),
    ?assertEqual(nomatch, binary:match(Printed, ~"synthetic.private.jwt")),
    zev_http:text(~"verified").

provider_request(<<"POST /auth/v1/token?grant_type=password ", _/binary>> = Request) ->
    case binary:match(Request, ~B|"password":"password"|) of
        nomatch -> zev_supabase_web_test_tls:reply(401, #{});
        _ -> zev_supabase_web_test_tls:reply(200, #{~"access_token" => ~"synthetic.private.jwt",
            ~"refresh_token" => ~"synthetic.refresh.token", ~"expires_in" => 3600})
    end;
provider_request(<<"GET /auth/v1/user ", _/binary>> = Request) ->
    case binary:match(Request, ~"Authorization: Bearer synthetic.private.jwt\r\n") of
        {_, _} -> zev_supabase_web_test_tls:reply(200,
            #{~"id" => ~"00000000-0000-0000-0000-000000000001"});
        nomatch -> case binary:match(Request, ~"malformed.jwt") of
            nomatch -> zev_supabase_web_test_tls:reply(401, #{});
            _ -> zev_supabase_web_test_tls:reply(200, #{~"id" => ~"invalid-identity"})
        end
    end;
provider_request(<<"GET /rest/v1/todos?", _/binary>> = Request) ->
    {_, _} = binary:match(Request, ~"Authorization: Bearer synthetic.private.jwt\r\n"),
    {_, _} = binary:match(Request, ~"apikey: sb_publishable_test\r\n"),
    {_, _} = binary:match(Request, ~"owner_id=eq.00000000-0000-0000-0000-000000000001"),
    zev_supabase_web_test_tls:reply(200, [#{~"title" => ~"Private todo"}]);
provider_request(<<"POST /auth/v1/logout?scope=local ", _/binary>>) ->
    zev_supabase_web_test_tls:reply(204, #{}).

bearer_never_falls_back_test() ->
    Require = zev_supabase_web:require(#{auth => bearer}),
    Web = zev_supabase_web:middleware(provider()),
    Run = zev_http:pipeline([Web, Require], fun no_handler/1),
    [?assertEqual(401, maps:get(status, Run(ctx(#{~"authorization" => Value,
        ~"cookie" => ~"signed-in-browser-cookie"})))) || Value <-
        [<<>>, ~"Basic abc", ~"Bearer", ~"Bearer ", ~"Bearer  abc", ~"Bearer abc def",
         <<"Bearer abc\r\n">>, ~"Bearer abc,def", ~" Bearer abc", ~"Bearer abc\t",
         <<"B", 255, "arer abc">>]],
    %% Case-insensitive scheme reaches checked provider identity; refusal is 503.
    ?assertEqual(503, maps:get(status, Run(ctx(#{~"authorization" => ~"bEaReR synthetic-token"})))),
    Local = zev_http:pipeline([zev_supabase_web:middleware(local()), Require], fun no_handler/1),
    ?assertEqual(401, maps:get(status, Local(ctx(#{~"authorization" => ~"Bearer synthetic-token"})))),
    Nested = zev_http:pipeline([Web, Web], fun no_handler/1),
    ?assertError(nested_supabase_middleware, Nested(ctx())).

public_response_and_logout_cache_test() ->
    Middleware = zev_supabase_web:middleware(local()),
    ?assertEqual({render, #{}}, Middleware(ctx(), fun(_) -> {render, #{}} end)),
    ?assertMatch(#{headers := #{~"cache-control" := ~"public, max-age=60"}},
        Middleware(ctx(), fun(_) -> zev_http:header(~"cache-control", ~"public, max-age=60",
            zev_http:text(~"public")) end)),
    ?assertMatch({render, #{}, #{headers := #{~"cache-control" := ~"no-store"},
        response_metadata := #{zev_session := [clear]}}},
        Middleware(ctx(), fun(Ctx) -> zev_supabase_web:sign_out(Ctx, {render, #{}}) end)).

with_store(Fun) ->
    {ok, Store} = zev_session_memory:start_link(#{}),
    try Fun(Store) after gen_server:stop(Store) end.
run(Store, Connection, Cookie, Protected, Handler) ->
    Session = zev_session:middleware(#{store => {zev_session_memory, Store},
        namespace => ~"web_test", origin => ~"https://app.test"}),
    Pipeline = zev_http:pipeline([Session, zev_supabase_web:middleware(Connection) | Protected], Handler),
    Pipeline(ctx(#{~"cookie" => Cookie})).
cookie(#{cookies := Cookies}) ->
    {Value, _} = maps:get(~"__Host-zev_web_test", Cookies),
    <<"__Host-zev_web_test=", Value/binary>>.

configuration_secret_safety_test() ->
    Secret = ~"sb_secret_SYNTHETIC_CONFIG_MUST_STAY_PRIVATE",
    Public = client(publishable),
    RawClient = #{key => fun() -> Secret end},
    Cases = [
        {#{client => RawClient, verify => Secret}, verify, {expected_function, 2}},
        {#{client => Public, authority => Secret}, authority, expected_authority},
        {#{client => Public, authority => name, callback_url =>
            <<"https://", Secret/binary, "@app.test/callback">>}, callback_url, expected_callback_url},
        {#{client => Public, authority => name, callback_url =>
            <<"https://app.test:", Secret/binary, "/callback">>}, callback_url, expected_callback_url},
        {#{client => Public, authority => name, authority_options => Secret}, authority_options, expected_map},
        {#{client => Public, authority => name, Secret => Secret}, options, unknown_keys}],
    [assert_safe_error(fun() -> zev_supabase_web:new(Bad) end,
        {invalid_option, supabase_web, Key, Reason}, Secret) || {Bad, Key, Reason} <- Cases],
    assert_safe_error(fun() -> zev_supabase_web:from_env(#{env => Secret}) end,
        {invalid_option, supabase_web, env, expected_map}, Secret),
    %% Nested authority validation still occurs when building supervised children.
    Nested = zev_supabase_web:new(#{client => Public, authority => name,
        authority_options => #{idle_timeout_ms => Secret}}),
    assert_safe_error(fun() -> zev_supabase_web:children(Nested) end,
        {invalid_option, supabase_sessions, idle_timeout_ms, expected_positive_integer}, Secret).

assert_safe_error(Run, Expected, Secret) ->
    try Run() of _ -> error(expected_configuration_error)
    catch error:Reason:Stack ->
        ?assertEqual(Expected, Reason),
        Printed = iolist_to_binary([io_lib:format("~tp ~tp", [Reason, Stack]),
            erl_error:format_exception(error, Reason, Stack)]),
        ?assertEqual(nomatch, binary:match(Printed, Secret))
    end.

json_guard_test() ->
    Web = zev_supabase_web:middleware(provider()),
    Guard = fun(Mode, Headers) ->
        Run = zev_http:pipeline([Web, zev_supabase_web:require(#{auth => Mode, errors => json})],
            fun no_handler/1),
        Run(ctx(Headers))
    end,
    #{status := 401, headers := #{~"www-authenticate" := ~"Bearer"}, body := Body} =
        Guard(bearer, #{}),
    ?assertEqual(#{~"error" => ~"unauthorized"}, json:decode(iolist_to_binary(Body))),
    #{status := 503, body := Failure} = Guard(bearer, #{~"authorization" => ~"Bearer test"}),
    ?assertEqual(#{~"error" => ~"unavailable"}, json:decode(iolist_to_binary(Failure))),
    ?assertError({invalid_option, supabase_web, errors, expected_default_or_json}, zev_supabase_web:require(#{errors => xml})).
