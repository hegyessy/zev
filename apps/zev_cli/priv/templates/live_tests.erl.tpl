-module(@@MODULE@@_tests).
-include_lib("eunit/include/eunit.hrl").

greeting_test() ->
    {ok, Initial} = @@MODULE@@:mount(#{live => #{region => ~"main"}}),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(@@MODULE@@:render(Initial)), ~"Hello, stranger.")),
    {ok, Updated} = @@MODULE@@:handle_event(~"preview", #{~"name" => ~"<Ada>"}, Initial),
    Html = iolist_to_binary(@@MODULE@@:render(Updated)),
    ?assertNotEqual(nomatch, binary:match(Html, ~"&lt;Ada&gt;")),
    ?assertEqual(nomatch, binary:match(Html, ~"<Ada>")),
    ?assertEqual({ok, Updated}, @@MODULE@@:handle_event(~"unknown", #{}, Updated)).
