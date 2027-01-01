-module(zev_render_resources_tests).
-include_lib("eunit/include/eunit.hrl").

custom_engine_reload_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-render-resources-" ++ integer_to_list(erlang:unique_integer([positive]))),
    File = filename:join(Root, "article.txt"),
    ok = filelib:ensure_dir(File),
    ok = file:write_file(File, <<"before">>),
    Options = #{prefix => <<"article:">>},
    {ok, _} = zev:start(zev_test_resource_renderer, #{port => 0, request_log => false,
        static => false, views => #{directory => Root, engine => custom,
            engines => #{custom => {zev_test_resource_renderer, Options}}}}),
    try
        {Initial, OldApp} = snapshot(),
        ?assertEqual(<<"article:before">>, body(OldApp)),
        ok = file:write_file(File, <<"after">>),
        ?assertEqual(<<"article:before">>, body(OldApp)),
        ok = zev_resources:reload(zev_test_resource_renderer),
        {Updated, NewApp} = snapshot(),
        ?assertNotEqual(Initial, Updated),
        ?assertEqual(<<"article:after">>, body(NewApp)),
        ?assertEqual(<<"article:before">>, body(OldApp)),
        ok = file:write_file(File, <<"broken">>),
        ?assertMatch({error, {error, {renderer_prepare_failed, custom,
            zev_test_resource_renderer, invalid_article}}},
            zev_resources:reload(zev_test_resource_renderer)),
        ?assertEqual({Updated, NewApp}, snapshot()),
        ok = file:write_file(File, <<"recovered">>),
        ok = zev_resources:reload(zev_test_resource_renderer),
        {_, Recovered} = snapshot(),
        ?assertEqual(<<"article:recovered">>, body(Recovered))
    after
        zev:stop(zev_test_resource_renderer), file:del_dir_r(Root)
    end.

direct_middleware_uses_prepared_registration_test() ->
    Config = #{engine => custom, engines => #{custom => {zev_test_resource_renderer,
        #{prefix => <<"direct:">>, source => <<"loaded">>}}}},
    App = zev_web:compile(zev_test_resource_renderer:routes(), [zev_view:middleware(Config)]),
    ?assertEqual(<<"direct:loaded">>, body(App)).

explicit_mustache_templates_remain_fixed_test() ->
    Loaded = #{templates => #{<<"fixed">> => bbmustache:parse_binary(<<"fixed">>)}},
    App = zev:compile(zev_test_resource_renderer, #{static => false,
        views => #{engines => #{mustache => {zev_mustache, Loaded}}}}),
    ?assert(is_function(App)),
    ?assertEqual(Loaded, zev_mustache:prepare("/no-such-directory", Loaded)).

snapshot() -> persistent_term:get({zev_resources, zev_test_resource_renderer}).
body(App) ->
    #{status := 200, body := Html} = zev_web:handle(App, zev_web:request(get, <<"/">>)),
    iolist_to_binary(Html).

unavailable_snapshot_test() ->
    Handler = zev_resources:handler(?MODULE),
    ?assertMatch(#{status := 503, body := ~"Service Unavailable"}, Handler(#{})).
