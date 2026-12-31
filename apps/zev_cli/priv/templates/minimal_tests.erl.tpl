-module(@@APP@@_tests).
-include_lib("eunit/include/eunit.hrl").

pages_test() ->
    App = zev:compile(@@APP@@, #{port => 0, request_log => false}),
    lists:foreach(fun({Path, Status}) ->
        #{status := Status, body := Body} = zev_web:handle(App, zev_web:request(get, Path)),
        ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Body), ~"<main>"))
    end, [{~"/", 200}, {~"/missing", 404}]).
