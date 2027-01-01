-module(zev_asset_integration_tests).
-include_lib("eunit/include/eunit.hrl").
-export([routes/0]).

routes() -> [
    {get, ~"/", zev_view:page(~"page")},
    {get, ~"/url", fun(Ctx) -> zev_http:text(zev_assets:url(Ctx, ~"app_js")) end}
].

plain_asset_helper_test() -> with_fixture(fun(Root, Static, Views) ->
    ok = file:write_file(filename:join(Static, "app_js"), ~"plain bytes"),
    App = zev:compile(?MODULE, config(Root, Static, Views, false)),
    ?assertEqual(~"<script src=\"/nested/assets/app_js\"></script>", body(App, ~"/")),
    ?assertEqual(~"/nested/assets/app_js", body(App, ~"/url")),
    ?assertError({unknown_asset, ~"missing"}, zev_assets:url(#{assets => #{urls => #{}}}, ~"missing")),
    ok = file:delete(filename:join(Static, "app_js")),
    %% The previously prepared URL and bytes still belong to the same snapshot.
    ?assertEqual(~"plain bytes", body(App, ~"/nested/assets/app_js")),
    Missing = zev:compile(?MODULE, config(Root, Static, Views, false)),
    ?assertMatch(#{status := 500}, request(Missing, ~"/"))
end).

asset_binding_cost_test() -> with_fixture(fun(Root, Static, Views) ->
    ok = file:write_file(filename:join(Views, "page.mustache"),
        ~"{{assets.prefix}}|{{assets.urls.app_js}}|{{#asset}}app_js{{/asset}}"),
    Config = config(Root, Static, Views, false),
    Calls = fun(Count) ->
        Files = maps:from_list([{integer_to_binary(N), ~"file"} || N <- lists:seq(1, Count - 1)]),
        Include = fun() -> Files#{~"app_js" => ~"script"} end,
        Options = (maps:get(static, Config))#{include => [Include]},
        App = zev:compile(?MODULE, Config#{static => Options}),
        Session = trace:session_create(asset_render, self(), []),
        try
            Normalize = {zev_mustache, normalize, 3},
            1 = trace:function(Session, Normalize, true, [call_count]),
            ?assertEqual(~"/nested/assets|/nested/assets/app_js|/nested/assets/app_js", body(App, ~"/")),
            {call_count, Total} = trace:info(Session, Normalize, call_count),
            Total
        after
            trace:session_destroy(Session)
        end
    end,
    ?assertEqual(Calls(10), Calls(1000))
end).

manifest_serving_test() -> with_fixture(fun(Root, Static, Views) ->
    Bytes = binary:copy(~"export const message = 'ready';\n", 100),
    Manifest = build(Static, Bytes),
    File = filename:join(Root, "asset-manifest.json"),
    ok = file:write_file(File, zev_asset_manifest:encode(Manifest)),
    ok = file:write_file(filename:join(Static, "site.css"), ~"body{}"),
    Options = config(Root, Static, Views, #{file => File}),
    Linked = filename:join(Root, "linked-static"),
    ok = file:make_symlink(Static, Linked),
    ?assertError({invalid_asset_manifest, {invalid_static_directory, Linked}},
        zev:compile(?MODULE, Options#{static => #{directory => Linked}})),
    App = zev:compile(?MODULE, Options),
    Url = zev_asset_manifest:url(Manifest, ~"app_js", ~"/nested/assets"),
    ?assertEqual(Url, body(App, ~"/url")),
    ?assertEqual(<<"<script src=\"", Url/binary, "\"></script>">>, body(App, ~"/")),
    #{body := Bytes, headers := Headers} = request(App, Url),
    ?assertEqual(~"public, max-age=31536000, immutable", maps:get(~"cache-control", Headers)),
    ?assertMatch(#{headers := #{~"cache-control" := ~"no-cache"}}, request(App, ~"/nested/assets/site.css")),
    Tag = maps:get(~"etag", Headers),
    ?assertMatch(#{status := 304}, zev_web:handle(App, zev_web:request(get, Url,
        #{headers => #{~"if-none-match" => Tag}}))),
    #{body := Gzip} = zev_web:handle(App, zev_web:request(get, Url,
        #{headers => #{~"accept-encoding" => ~"gzip"}})),
    ?assertEqual(Bytes, zlib:gunzip(Gzip)),
    External = zev:compile(?MODULE, Options#{static => false,
        asset_manifest => #{file => File, base => ~"https://cdn.example.test/nested/assets"}}),
    ?assertEqual(zev_asset_manifest:url(Manifest, ~"app_js", ~"https://cdn.example.test/nested/assets"),
        body(External, ~"/url")),
    ?assertMatch(#{status := 404}, request(External, Url)),
    %% An alias cannot silently become a mutable filename.
    ok = file:write_file(filename:join(Views, "page.mustache"), ~"{{#asset}}site.css{{/asset}}"),
    Strict = zev:compile(?MODULE, Options),
    ?assertMatch(#{status := 500}, request(Strict, ~"/"))
end).

included_assets_with_manifest_test() -> with_fixture(fun(Root, Static, Views) ->
    Manifest = build(Static, ~"fingerprinted script"),
    File = filename:join(Root, "asset-manifest.json"),
    ok = file:write_file(File, zev_asset_manifest:encode(Manifest)),
    Script = ~"included script",
    Include = [fun() -> #{~"zev-live.js" => Script} end],
    Options0 = config(Root, Static, Views,
        #{file => File, base => ~"https://cdn.example.test/assets"}),
    Options = Options0#{static => (maps:get(static, Options0))#{include => Include}},
    App = zev:compile(?MODULE, Options),
    ?assertEqual(zev_asset_manifest:url(Manifest, ~"app_js", ~"https://cdn.example.test/assets"),
        body(App, ~"/url")),
    ok = file:write_file(filename:join(Views, "page.mustache"),
        ~"<script src=\"{{#asset}}zev-live.js{{/asset}}\"></script>"),
    Local = zev:compile(?MODULE, Options),
    ?assertEqual(~"<script src=\"/nested/assets/zev-live.js\"></script>", body(Local, ~"/")),
    ?assertMatch(#{body := Script, headers := #{~"cache-control" := ~"no-cache"}},
        request(Local, ~"/nested/assets/zev-live.js")),
    Collision = [fun() -> #{~"app_js" => ~"ambiguous alias"} end],
    ?assertError({duplicate_asset_name, ~"app_js"}, zev:compile(?MODULE,
        Options#{static => (maps:get(static, Options))#{include => Collision}}))
end).

manifest_reload_is_atomic_test() -> with_fixture(fun(Root, Static, Views) ->
    First = build(Static, ~"first"),
    File = filename:join(Root, "asset-manifest.json"),
    ok = file:write_file(File, zev_asset_manifest:encode(First)),
    Options = config(Root, Static, Views, #{file => File}),
    {ok, _} = zev:start(?MODULE, Options#{port => 0}),
    try
        Before = {_, Old} = persistent_term:get({zev_resources, ?MODULE}),
        FirstUrl = body(Old, ~"/url"),
        Second = build(Static, ~"second"),
        ok = file:write_file(File, zev_asset_manifest:encode(Second)),
        SecondPath = filename:join([Static, zev_asset_manifest:build(Second), ~"app.js"]),
        ok = file:write_file(SecondPath, ~"broken"),
        ?assertMatch({error, {error, {invalid_asset_manifest, _}}}, zev_resources:reload(?MODULE)),
        ?assertEqual(Before, persistent_term:get({zev_resources, ?MODULE})),
        ?assertEqual(~"first", body(Old, FirstUrl)),
        ok = file:write_file(SecondPath, ~"second"),
        ok = zev_resources:reload(?MODULE),
        {_, New} = persistent_term:get({zev_resources, ?MODULE}),
        SecondUrl = body(New, ~"/url"),
        ?assertNotEqual(FirstUrl, SecondUrl),
        ?assertEqual(~"second", body(New, SecondUrl)),
        ?assertEqual(FirstUrl, body(Old, ~"/url")),
        ?assertEqual(~"first", body(Old, FirstUrl)),
        {ok, Watched} = zev_resources:directories(?MODULE),
        ?assert(lists:member(filename:absname(File), Watched)),
        ?assertNot(lists:member(filename:absname(Root), Watched))
    after zev:stop(?MODULE) end,
    %% Fresh startup also fails closed, rather than exposing an incomplete graph.
    ok = file:write_file(File, ~"{}"),
    ?assertError({invalid_asset_manifest, _}, zev:compile(?MODULE, Options))
end).

build(Static, Bytes) ->
    Manifest = zev_asset_manifest:create(#{~"app_js" => ~"app.js"},
        #{~"app.js" => #{bytes => byte_size(Bytes),
            sha256 => binary:encode_hex(crypto:hash(sha256, Bytes), lowercase)}}),
    Path = filename:join([Static, zev_asset_manifest:build(Manifest), ~"app.js"]),
    ok = filelib:ensure_dir(Path), ok = file:write_file(Path, Bytes), Manifest.

config(_Root, Static, Views, Manifest) -> #{request_log => false, startup_log => false,
    views => #{directory => Views}, static => #{directory => Static,
        public_directory => false, prefix => ~"/nested/assets"}, asset_manifest => Manifest}.

request(App, Path) -> zev_web:handle(App, zev_web:request(get, Path)).
body(App, Path) -> #{status := 200, body := Body} = request(App, Path), iolist_to_binary(Body).

with_fixture(Fun) ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-asset-integration-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Static = filename:join(Root, "static"), Views = filename:join(Root, "views"),
    ok = filelib:ensure_dir(filename:join(Static, "placeholder")),
    ok = filelib:ensure_dir(filename:join(Views, "page.mustache")),
    ok = file:write_file(filename:join(Views, "page.mustache"),
        ~"<script src=\"{{#asset}}app_js{{/asset}}\"></script>"),
    try Fun(Root, Static, Views) after file:del_dir_r(Root) end.
