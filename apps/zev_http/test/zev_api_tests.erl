-module(zev_api_tests).
-include_lib("eunit/include/eunit.hrl").

guards_test() ->
    Auth = zev_api:require_bearer(fun(~"secret") -> {ok, 42}; (_) -> denied end),
    Session = zev_api:require_session(fun(_) -> {ok, 42} end),
    Ctx = #{state => #{}, request => #{headers => #{~"cookie" => ~"signed"}}},
    Next = fun(C) -> zev_http:json(zev_api:principal(C)) end,
    ?assertMatch(#{status := 401, headers := #{~"www-authenticate" := ~"Bearer"}},
        Auth(Ctx, Next)),
    ?assertMatch(#{status := 200}, Session(Ctx, Next)),
    With = fun(Token) -> Ctx#{request := #{headers => #{~"authorization" => Token}}} end,
    [?assertMatch(#{status := 401}, Auth(With(T), Next)) ||
        T <- [~"Bearer secret, other", ~"Bearer  secret", ~"Bearer rejected", <<255>>]],
    #{status := 200, headers := #{~"cache-control" := ~"no-store"}, body := Body} =
        Auth(With(~"beAREr secret"), Next),
    ?assertEqual(42, json:decode(iolist_to_binary(Body))),
    Fail = zev_api:require_session(fun(_) -> error(private) end),
    ?assertMatch(#{status := 503}, Fail(Ctx, Next)),
    ?assertError(handler_error, Session(Ctx, fun(_) -> error(handler_error) end)).

render_test() ->
    Session = zev_api:require_session(fun(_) -> {ok, 1} end),
    ?assertMatch({render, #{}, #{headers := #{~"cache-control" := ~"no-store"}}},
        Session(#{state => #{}}, fun(_) -> {render, #{}} end)),
    Bearer = zev_api:require_bearer(fun(_) -> {ok, 1} end),
    Ctx = #{state => #{}, request => #{headers => #{~"authorization" => ~"Bearer x"}}},
    ?assertMatch({render, #{}, #{headers := #{~"cache-control" := ~"no-store", ~"vary" := ~"origin"}}},
        Bearer(Ctx, fun(_) -> {render, #{}, #{headers => #{~"vary" => ~"origin"}}} end)),
    Down = zev_api:require_bearer(fun(_) -> {error, unavailable} end),
    ?assertMatch(#{status := 503}, Down(Ctx, fun(_) -> error(denied) end)).
