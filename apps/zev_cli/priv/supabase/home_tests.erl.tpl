-module(@@APP@@_home_page_tests).
-include_lib("eunit/include/eunit.hrl").

page_test() ->
    %% Test the real routes, home page and layout with an explicit local renderer.
    %% Application config is read only when serving; no provider key is needed here.
    Directory = filename:join(code:priv_dir(@@APP@@), "views"),
    Templates = zev_mustache:prepare(Directory, #{}),
    View = zev_view:middleware(#{engine => mustache, layout => ~"layouts/site",
        engines => #{mustache => {zev_mustache, Templates}}}),
    App = zev_web:compile(@@APP@@:routes(), [View]),
    Response = zev_web:handle(App, zev_web:request(get, ~"/")),
    ?assertMatch(#{status := 200}, Response),
    Body = iolist_to_binary(maps:get(body, Response)),
    ?assertNotEqual(nomatch, binary:match(Body, ~"<h1>Welcome to @@APP@@</h1>")),
    ?assertNotEqual(nomatch, binary:match(Body, ~"<!doctype html>")).
