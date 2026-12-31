-module(optional_app_home_page_tests).
-include_lib("eunit/include/eunit.hrl").

page_test() ->
    zev_store:temporary(optional_app_db:models(), fun(Store) ->
        Assign = fun(Ctx, Next) -> Next(Ctx#{store => Store}) end,
        App = zev:compile(optional_app, #{port => 0, middleware => [Assign]}),
        {ok, []} = zev_store:all(Store, optional_app_member),
        {ok, #{id := 1}} = zev_store:create(Store, optional_app_member, #{name => ~"Test Reader"}),
        ?assertMatch(#{status := 200, body := ~"Test Reader"},
            zev_web:handle(App, zev_web:request(get, ~"/saved"))),
        Response = zev_web:handle(App, zev_web:request(get, ~"/")),
        ?assertMatch(#{status := 200}, Response),
        ?assertNotEqual(nomatch, binary:match(iolist_to_binary(maps:get(body, Response)),
            ~"<h1>Welcome to optional_app</h1>"))
    end).
