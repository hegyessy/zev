-module(@@MODULE@@_tests).
-include_lib("eunit/include/eunit.hrl").

page_test() ->
    %% No route registered yet; test the callback directly.
    ?assertMatch({render, #{title := <<"@@TITLE@@">>}}, @@MODULE@@:get(#{})).
