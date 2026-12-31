-module(@@MODULE@@_tests).
-include_lib("eunit/include/eunit.hrl").

handler_test() ->
    ?assertMatch(#{status := 200, body := <<"Ready">>}, @@MODULE@@:handle(#{})).
