-module(trail_tests).
-include_lib("eunit/include/eunit.hrl").

routes_test() ->
    Read = fun(P) -> trail_data:call({read, P}) end,
    [?assertEqual(invalid, Read(Path)) || Path <- [
        ~"//other.example", ~"https://other.example/", ~"/board#anchor",
        ~"/board?card=1&card=2", ~"/board?filter=no", ~"/board?card=9"]],
    ?assertMatch({detail, {~"1", _, _, _}}, Read(~"/board?card=1")),
    ok = trail_data:call({access, false}),
    ?assertEqual(denied, Read(~"/board")),
    ?assertEqual(denied, trail_data:call(note)),
    ?assertEqual(denied, trail_data:call({save, ~"stale"})),
    ok = trail_data:call({access, true}),
    ?assertEqual(#{saves => 0}, trail_data:call(stats)),
    ok = trail_data:call(delete),
    ?assertEqual(missing, Read(~"/board?card=1")),
    {list, _, Open} = Read(~"/board?filter=open"),
    ?assertEqual(4, length(Open)).
