-module(@@MODULE@@_tests).
-include_lib("eunit/include/eunit.hrl").

route_test() ->
    App = zev:compile(@@APP@@, #{port => 0, sessions => false}),
    ?assertMatch(#{status := 200},
        zev_web:handle(App, zev_web:request(@@METHOD@@, <<"@@PATH@@">>))).
