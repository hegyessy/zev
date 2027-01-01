-module(@@MODULE@@_tests).
-include_lib("eunit/include/eunit.hrl").

api_test() ->
    ?assertMatch(#{status := 200}, @@MODULE@@:get(#{})),
    Post = fun(Body) ->
        Request = zev_web:request(post, ~"/", #{
            headers => #{~"content-type" => ~"application/json"}, body => Body}),
        @@MODULE@@:post(#{request => Request, params => #{}, state => #{}})
    end,
    ?assertMatch(#{status := 400}, Post(~"{")),
    #{status := 422, body := Invalid} = Post(~"{}"),
    ?assertMatch(#{~"fields" := #{~"message" := ~"expected_text"}},
        json:decode(iolist_to_binary(Invalid))),
    #{status := 200, body := Reply} = Post(~B|{"message":"hello"}|),
    ?assertEqual(#{~"bytes" => 5}, json:decode(iolist_to_binary(Reply))).
