-module(zev_session_redis_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zev_session/include/zev_session_store_contract.hrl").

options_test() ->
    Config = #{connection => test_client, prefix => ~"shop"},
    ?assertError({invalid_option, session_redis, options, unknown_keys},
        zev_session_redis:new(Config#{~"secret" => ~"hidden"})),
    lists:foreach(fun({K, V}) ->
        ?assertError({invalid_option, session_redis, K, _},
            zev_session_redis:new(Config#{K => V}))
    end, [{connection, undefined}, {prefix, <<>>}, {max_sessions, 0}, {timeout, infinity},
          {idle_timeout_ms, -1}, {absolute_timeout_ms, 1 bsl 53}, {max_data_bytes, 1.5}]).

invalid_test() ->
    S = store(test_client, ~"shop", #{max_data_bytes => 64}),
    [?assertEqual({error, invalid}, call(S, Op)) ||
        Op <- [{load, {~"app", ~"short"}}, {revoke, {<<>>, crypto:strong_rand_bytes(32)}},
               {touch, key(1), 0}, {save, key(1), 1, []}, {create, key(1), #{}, <<>>},
               {renew, key(1), 1, invalid, #{}, token()}, invalid]],
    ?assertEqual({error, too_large}, call(S, {save, key(1), 1, #{x => binary:copy(<<1>>, 100)}})),
    ?assertEqual({error, unavailable}, call(S, {load, key(1)})).

failure_test() ->
    Map = term_to_binary(#{}),
    lists:foreach(fun single_request/1, [lost_reply, {error, ~"secret backend error"},
        {ok, [~"1", token(), <<Map/binary, 0>>]}, {ok, [~"1", token(), term_to_binary([])]}]).

single_request(Reply) ->
    %% Count requests even after a caller times out on an ambiguous write.
    Owner = self(),
    Client = spawn_link(fun Loop() ->
        receive
            {'$gen_call', From, _} ->
                Owner ! received,
                case Reply of
                    lost_reply -> ok;
                    _ -> gen_server:reply(From, Reply)
                end,
                Loop();
            stop -> ok
        end
    end),
    {_, S, _} = store(Client, ~"shop", #{timeout => 30}),
    ?assertEqual({error, unavailable}, zev_session_redis:request(S, {create, key(1), #{}, token()})),
    Monitor = monitor(process, Client),
    Client ! stop,
    receive {'DOWN', Monitor, process, Client, normal} -> ok end,
    receive received -> ok after 0 -> error(missing_request) end,
    receive received -> error(replayed) after 0 -> ok end.

store(Client, Prefix, Options) ->
    {zev_session_redis, zev_session_redis:new(Options#{connection => Client, prefix => Prefix}),
        fun() -> eredis:stop(Client) end}.

%% Only scripts/test_session_redis supplies a private Unix socket.
contract_test_() ->
    case os:getenv("ZEV_TEST_SESSION_SOCKET") of
        false -> [];
        _ -> tests(fun start/1) ++ [
            fixture(fun start/1, #{}, fun collision/1),
            fixture(fun start/1, #{max_sessions => 1, idle_timeout_ms => 50}, fun expire_capacity/1),
            fun two_clients/0, fun browser/0, fun failed_renewal/0]
    end.

client() ->
    {ok, Client} = eredis:start_link([{host, {local, os:getenv("ZEV_TEST_SESSION_SOCKET")}},
        {port, 0}, {reconnect_sleep, no_reconnect}]),
    Client.

start(Options) -> store(client(), crypto:strong_rand_bytes(16), Options).

collision(S) ->
    {ok, A} = create(S, 1),
    {ok, B} = create(S, 2),
    [?assertEqual({error, conflict}, call(S, {renew, key(1), 1, K, #{}, token()}))
        || K <- [key(1), key(2)]],
    ?assertEqual({ok, A}, call(S, {load, key(1)})),
    ?assertEqual({ok, B}, call(S, {load, key(2)})).

expire_capacity(S) ->
    {ok, _} = create(S, 1),
    timer:sleep(80),
    ?assertMatch({ok, _}, create(S, 2)).

two_clients() ->
    Prefix = crypto:strong_rand_bytes(16),
    {_, _, CloseA} = A = store(client(), Prefix, #{}),
    {_, _, CloseB} = B = store(client(), Prefix, #{}),
    try
        {ok, First} = create(A, 1),
        ?assertEqual({ok, First}, call(B, {load, key(1)})),
        Parent = self(), Ref = make_ref(),
        [spawn_link(fun() ->
            Parent ! {Ref, call(S, {renew, key(1), 1, key(N), #{n => N}, token()})}
        end) || {S, N} <- [{A, 2}, {B, 3}]],
        Replies = [receive {Ref, R} -> R after 2000 -> error(timeout) end || _ <- [a,b]],
        ?assertMatch([{error, conflict}, {ok, _}], lists:sort(Replies)),
        ?assertEqual(not_found, call(A, {load, key(1)})),
        ?assertMatch([not_found, {ok, _}], lists:sort([call(B, {load, key(N)}) || N <- [2,3]]))
    after CloseA(), CloseB() end.

browser() ->
    Prefix = crypto:strong_rand_bytes(16),
    {_, _, CloseA} = A = store(client(), Prefix, #{}),
    {_, _, CloseB} = B = store(client(), Prefix, #{}),
    try
        First = browser_request(A, <<>>, fun(_) ->
            zev_session:put(name, ~"Ada", zev_http:text(~"saved"))
        end),
        #{cookies := #{~"__Host-zev_shop" := {Id, _}}} = First,
        Cookie = <<"__Host-zev_shop=", Id/binary>>,
        #{status := 200} = browser_request(B, Cookie, fun(Ctx) ->
            ?assertEqual(~"Ada", zev_session:get(name, Ctx)),
            zev_session:clear(zev_http:text(~"bye"))
        end),
        #{status := 200} = browser_request(A, Cookie, fun(Ctx) ->
            ?assertEqual(undefined, zev_session:get(name, Ctx)),
            zev_http:text(~"anonymous")
        end)
    after CloseA(), CloseB() end.

browser_request({Module, Store, _}, Cookie, Handler) ->
    Middleware = zev_session:middleware(#{store => {Module, Store}, namespace => ~"shop",
        origin => ~"https://app.test"}),
    Middleware(#{request => #{method => ~"GET", headers => #{~"cookie" => Cookie}},
        state => #{}}, Handler).

failed_renewal() ->
    %% Deny the command that activates a replacement credential.
    Prefix = crypto:strong_rand_bytes(16),
    Admin = client(), Restricted = client(),
    Name = binary:encode_hex(Prefix), Password = token(),
    {_, _, CloseA} = A = store(Admin, Prefix, #{}),
    {_, _, CloseB} = B = store(Restricted, Prefix, #{}),
    try
        {ok, First} = create(A, 1),
        {ok, ~"OK"} = eredis:q(Admin, ["ACL", "SETUSER", Name, "on", <<">", Password/binary>>,
            <<"~zev:session:1:", Name/binary, ":*">>,
            "+eval", "+get", "+set", "+zcount", "+zscore", "+zremrangebyrank", "+time", "+del"]),
        {ok, ~"OK"} = eredis:q(Restricted, ["AUTH", Name, Password]),
        ?assertEqual({error, unavailable}, call(B, {renew, key(1), 1, key(2), #{}, token()})),
        ?assertEqual({ok, First}, call(A, {load, key(1)})),
        ?assertEqual(not_found, call(A, {load, key(2)}))
    after
        CloseB(),
        eredis:q(Admin, ["ACL", "DELUSER", Name]),
        CloseA()
    end.
