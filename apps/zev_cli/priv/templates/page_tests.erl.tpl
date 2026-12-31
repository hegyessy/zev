-module(@@MODULE@@_tests).
-include_lib("eunit/include/eunit.hrl").

page_test() ->
    %% Exercise routing, the page, its template, and the layout without a socket.
    App = zev:compile(@@APP@@, #{port => 0, sessions => false}),
    Response = zev_web:handle(App, zev_web:request(get, <<"@@PATH@@">>)),
    ?assertMatch(#{status := 200}, Response),
    Body = iolist_to_binary(maps:get(body, Response)),
    ?assertNotEqual(nomatch, binary:match(Body, <<"<h1>@@TITLE@@</h1>">>))@@SCRIPT_ASSERTION@@.
