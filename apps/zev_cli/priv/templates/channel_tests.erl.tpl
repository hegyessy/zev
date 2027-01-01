-module(@@MODULE@@_tests).
-include_lib("eunit/include/eunit.hrl").

native_test() ->
    ?assertEqual({error, forbidden}, @@MODULE@@:authenticate(~"invalid")),
    ?assertNot(@@MODULE@@:authorize(anonymous, ~"@@NAME@@", join)),
    ?assertEqual({error, forbidden}, @@MODULE@@:init(anonymous, ~"/wrong", #{})),
    {ok, reader, _} = @@MODULE@@:init(reader, ~"@@NAME@@", #{}),
    ?assertEqual({#{topic => ~"@@NAME@@"}, reader}, @@MODULE@@:view(reader)),
    ?assertEqual({error, forbidden, reader}, @@MODULE@@:handle_request(#{}, reader)),
    Handle = fun(H) ->
        @@MODULE@@:handle(#{state => #{}, params => #{}, request => zev_web:request(get, ~"/", #{headers => H})})
    end,
    ?assertMatch(#{status := 426}, Handle(#{})),
    [?assertMatch(#{status := 403}, Handle(#{Key => ~"unexpected"}))
        || Key <- [~"origin", ~"cookie", ~"authorization"]].
