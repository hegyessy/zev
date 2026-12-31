-module(zev_routes_tests).
-include_lib("eunit/include/eunit.hrl").

assembled_inventory_test() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-routes-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Dir, "nested/main.css")),
    try
        ok = file:write_file(filename:join(Dir, "nested/main.css"), <<"body {}">>),
        ok = file:write_file(filename:join(Dir, ".secret"), <<"private">>),
        ok = file:make_symlink("nested/main.css", filename:join(Dir, "alias.css")),
        Overrides = #{port => 0, views => false,
            static => #{directory => Dir, prefix => <<"/assets">>}},
        Expected = [#{method => <<"GET">>, path => <<"/">>},
            #{method => <<"GET">>, path => <<"/assets/nested/main.css">>}],
        ?assertEqual(Expected, zev:routes(zev_test_worker_app, Overrides)),
        ?assertEqual(undefined, whereis(zev_test_worker)),
        App = zev:compile(zev_test_worker_app, Overrides),
        ?assertMatch(#{status := 200},
            zev_web:handle(App, zev_web:request(get, <<"/assets/nested/main.css">>))),
        ok = file:delete(filename:join(Dir, "nested/main.css")),
        ?assertEqual([#{method => <<"GET">>, path => <<"/">>}],
            zev:routes(zev_test_worker_app, Overrides)),
        ?assertEqual([#{method => <<"GET">>, path => <<"/">>}],
            zev:routes(zev_test_config_app, #{port => 0, static => false})),
        ok = file:write_file(filename:join(Dir, "new.css"), <<"body {}">>),
        ?assertError({static_size_limit, 1}, zev:routes(zev_test_worker_app,
            Overrides#{static => #{directory => Dir, max_bytes => 1}}))
    after file:del_dir_r(Dir)
    end.
