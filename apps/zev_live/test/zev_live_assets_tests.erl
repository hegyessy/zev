-module(zev_live_assets_tests).
-include_lib("eunit/include/eunit.hrl").

public_client_assets_test() ->
    Assets = zev_live:assets(),
    ?assertEqual([~"zev-live.js"], maps:keys(Assets)),
    Script = maps:get(~"zev-live.js", Assets),
    ?assert(is_binary(Script)),
    Dir = code:priv_dir(zev_live),
    {ok, Morph} = file:read_file(filename:join(Dir, "zev-morph.js")),
    {ok, Client} = file:read_file(filename:join(Dir, "zev-live.js")),
    ?assertEqual(<<Morph/binary, "\n;\n", Client/binary>>, Script),
    Handler = zev_live:client(),
    #{status := 200, headers := Headers, body := Standalone} = Handler(#{}),
    ?assertEqual(Script, iolist_to_binary(Standalone)),
    ?assertEqual(~"text/javascript; charset=utf-8", maps:get(~"content-type", Headers)),
    ?assertEqual(~"no-cache", maps:get(~"cache-control", Headers)).
