-module(@@MODULE@@_tests).
-export([routes/0, config/0]).
-include_lib("eunit/include/eunit.hrl").

page_test() ->
    %% Exercise the printed route in isolation with the application's views and assets.
    %% Test application route wiring and access policies separately after registration.
    App = zev:compile(?MODULE, #{port => 0, sessions => false}),
    Response = zev_web:handle(App, zev_web:request(get, <<"@@PATH@@">>)),
    ?assertMatch(#{status := 200}, Response),
    Body = iolist_to_binary(maps:get(body, Response)),
    ?assertNotEqual(nomatch, binary:match(Body, <<"<h1>@@TITLE@@</h1>">>)).

routes() ->
    [@@ROUTE@@].

config() ->
    maps:with([views, static, asset_manifest],
        zev:config(@@APP@@, #{port => 0, sessions => false})).
