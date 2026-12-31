-module(@@PAGE@@_tests).
-include_lib("eunit/include/eunit.hrl").

journal_test() ->
    App = zev:compile(@@APP@@, #{port => 0, sessions => false}),
    Index = response(App, ~"@@PATH@@"),
    ?assertMatch(#{status := 200}, Index),
    Body = iolist_to_binary(maps:get(body, Index)),
    ?assertNotEqual(nomatch, binary:match(Body, ~"@@PATH@@/welcome")),
    ?assertNotEqual(nomatch, binary:match(Body, ~"@@PATH@@/field-notes")),
    ?assertMatch(#{status := 200}, response(App, ~"@@PATH@@/welcome/")),
    Feature = response(App, ~"@@PATH@@/field-notes/"),
    ?assertMatch(#{status := 200}, Feature),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(maps:get(body, Feature)), ~"field-notes-story")),
    ?assertMatch(#{status := 404}, response(App, ~"@@PATH@@/missing-post")).

response(App, Path) ->
    zev_web:handle(App, zev_web:request(get, Path)).
