-module(@@PAGE@@_tests).
@@BROWSER_EXPORT@@-include_lib("eunit/include/eunit.hrl").

new_form_test() ->
    {render, Data, #{status := 200}} = @@PAGE@@:new(#{}),
    ?assertMatch(#{view := ~"new", field_errors := #{}}, Data),
    ?assertEqual(@@PATHS@@:index(), maps:get(action, Data)).

invalid_id_test() ->
    [begin
        Response = @@PAGE@@:show(#{store => unused, params => #{~"id" => Id}}),
        ?assertMatch(#{status := 404}, Response)
    end || Id <- [~"0", ~"-1", ~"wrong", ~"9223372036854775808"]].

@@BROWSER_TESTS@@
