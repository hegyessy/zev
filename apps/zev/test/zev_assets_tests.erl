-module(zev_assets_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

asset_extensions_test() -> with_files(fun(Dir, _) ->
    Types = [{~"PHOTO.JPG", ~"image/jpeg"}, {~"page.htm", ~"text/html; charset=utf-8"},
        {~"data.Csv", ~"text/csv; charset=utf-8"}, {~"x.xyz", ~"application/octet-stream"}],
    [ok = file:write_file(filename:join(Dir, Name), ~"sample") || {Name, _} <- Types],
    App = zev_web:compile(zev_assets:routes(#{directory => Dir, prefix => ~"/assets", max_bytes => 10000})),
    [?assertMatch(#{headers := #{~"content-type" := Type}},
        root_get(App, <<"/assets/", Name/binary>>, #{})) || {Name, Type} <- Types],
    ?assertError({invalid_option, static, max_bytes, {expected_integer_range, 0, infinity}},
        zev:config(zev_test_hello_app, #{static => #{max_bytes => -1}}))
end).

included_assets_test() -> with_files(fun(Dir, Css) ->
    Script = binary:copy(~"console.log('ready');\n", 100),
    Include = [fun() -> #{~"zev-live.js" => Script} end],
    Static = #{directory => Dir, prefix => ~"/nested/assets", max_bytes => 16777216,
        include => Include},
    {Routes, Assets} = zev_assets:prepare(Static, false),
    Url = zev_assets:url(#{assets => Assets}, ~"zev-live.js"),
    ?assertEqual(~"/nested/assets/zev-live.js", Url),
    ?assertEqual(~"/nested/assets/site.css", zev_assets:url(#{assets => Assets}, ~"site.css")),
    App = zev_web:compile(Routes),
    #{status := 200, headers := Headers, body := Script} = root_get(App, Url, #{}),
    ?assertEqual(~"text/javascript; charset=utf-8", maps:get(~"content-type", Headers)),
    ?assertEqual(~"no-cache", maps:get(~"cache-control", Headers)),
    Tag = maps:get(~"etag", Headers),
    ?assertMatch(#{status := 304, body := <<>>},
        root_get(App, Url, #{~"if-none-match" => Tag})),
    #{headers := GzipHeaders, body := Compressed} = root_get(App, Url,
        #{~"accept-encoding" => ~"gzip"}),
    ?assertEqual(Script, zlib:gunzip(Compressed)),
    ?assertNotEqual(Tag, maps:get(~"etag", GzipHeaders)),
    ?assertMatch(#{body := Css}, root_get(App, ~"/nested/assets/site.css", #{})),
    Inventory = zev:routes(zev_test_hello_app, #{views => false, static => Static}),
    ?assert(lists:member(#{method => ~"GET", path => Url}, Inventory)),
    Disabled = zev:compile(zev_test_hello_app, #{views => false, static => false}),
    ?assertMatch(#{status := 404}, root_get(Disabled, Url, #{})),
    ?assertError({invalid_option, static, include, expected_asset_function_list},
        zev:config(zev_test_hello_app, #{static => #{include => [zev_live]}})),
    ?assertError({invalid_option, static, include, expected_binary_asset_map},
        zev_assets:routes(Static#{include => [fun() -> #{~"bad.js" => [~"iodata"]} end]})),
    lists:foreach(fun(Name) ->
        ?assertError({invalid_static_name, Name}, zev_assets:routes(
            Static#{include => [fun() -> #{Name => ~"invalid"} end]}))
    end, [~"site.css\n", ~"bad name.js", ~"../outside.js", ~"./file.js"]),
    Duplicate = fun() -> #{~"site.css" => ~"duplicate"} end,
    try zev_assets:routes(Static#{include => [Duplicate]}) of
        _ -> ?assert(false)
    catch error:{duplicate_route, ~"GET"} = Reason:Stack ->
        Message = zev_errors:format({error, Reason, Stack}),
        ?assertNotEqual(nomatch, binary:match(Message, ~"/nested/assets/site.css"))
    end,
    ?assertError({duplicate_route, ~"GET"}, zev_assets:routes(Static#{include => Include ++ Include})),
    Public = filename:join(Dir, "public"),
    ok = filelib:ensure_dir(filename:join(Public, "nested/assets/zev-live.js")),
    ok = file:write_file(filename:join(Public, "nested/assets/zev-live.js"), ~"duplicate"),
    ?assertError({duplicate_route, ~"GET"}, zev_assets:routes(Static#{public_directory => Public}))
end).

included_budget_test() -> with_files(fun(Dir, Css) ->
    Script = binary:copy(~"console.log('ready');\n", 100),
    Base = #{include => [fun() -> #{~"client.js" => Script} end]},
    OriginalBytes = byte_size(Css) + byte_size(Script),
    TooSmall = OriginalBytes - 1,
    ?assertError({static_size_limit, TooSmall}, app(Dir, Base#{max_bytes => TooSmall})),
    CompressedCss = byte_size(zlib:gzip(Css)),
    CompressedScript = byte_size(zlib:gzip(Script)),
    lists:foreach(fun(Options) ->
        App = app(Dir, maps:merge(Base, Options)),
        #{headers := Headers, body := Script} = at(App, get, "client.js",
            #{~"accept-encoding" => ~"gzip"}),
        ?assertNot(maps:is_key(~"content-encoding", Headers))
    end, [#{compress => false}, #{max_bytes => OriginalBytes},
        #{max_bytes => OriginalBytes + CompressedCss + CompressedScript - 1}]),
    Full = app(Dir, Base#{max_bytes => OriginalBytes + CompressedCss + CompressedScript}),
    #{headers := #{~"content-encoding" := ~"gzip"}, body := Compressed} =
        at(Full, get, "client.js", #{~"accept-encoding" => ~"gzip"}),
    ?assertEqual(Script, zlib:gunzip(Compressed))
end).

included_socket_reload_test() -> with_files(fun(Dir, _) ->
    Source = filename:join(Dir, "client-source"),
    First = binary:copy(~"console.log('first');\n", 100),
    Second = binary:copy(~"console.log('second');\n", 100),
    ok = file:write_file(Source, First),
    Include = [fun() -> {ok, Body} = file:read_file(Source), #{~"client.js" => Body} end],
    {ok, _} = zev:start(zev_test_hello_app, #{port => 0, views => false,
        request_log => false, startup_log => false,
        static => #{directory => Dir, prefix => ~"/nested/assets", include => Include}}),
    try
        Port = zev:port(zev_test_hello_app),
        Path = ~"/nested/assets/client.js", Encoding = #{~"accept-encoding" => ~"gzip"},
        {200, Headers, Compressed} = wire(Port, ~"GET", Path, Encoding),
        ?assertEqual(First, zlib:gunzip(Compressed)),
        {200, HeadHeaders, <<>>} = wire(Port, ~"HEAD", Path, Encoding),
        ?assertEqual(maps:remove(~"date", Headers), maps:remove(~"date", HeadHeaders)),
        Tag = maps:get(~"etag", Headers),
        ok = file:write_file(Source, Second),
        ?assertMatch({304, _, <<>>}, wire(Port, ~"GET", Path, Encoding#{~"if-none-match" => Tag})),
        ok = zev:reload_resources(zev_test_hello_app),
        {200, ChangedHeaders, Changed} = wire(Port, ~"GET", Path, Encoding#{~"if-none-match" => Tag}),
        ?assertEqual(Second, zlib:gunzip(Changed)),
        ChangedTag = maps:get(~"etag", ChangedHeaders),
        ok = file:delete(Source),
        ?assertMatch({error, _}, zev:reload_resources(zev_test_hello_app)),
        ?assertMatch({304, _, <<>>}, wire(Port, ~"GET", Path,
            Encoding#{~"if-none-match" => ChangedTag}))
    after zev:stop(zev_test_hello_app) end
end).

public_files_test() ->
    with_files(fun(Dir, Css) ->
        Public = filename:join(Dir, "public"),
        Security = filename:join(Public, ".well-known/security.txt"),
        ok = filelib:ensure_dir(Security),
        ok = file:write_file(Security, ~"Contact: mailto:security@example.test\n"),
        ok = file:write_file(filename:join(Public, "robots.txt"), ~"User-agent: *\nDisallow:\n"),
        Json = binary:copy(~" ", 1100),
        ok = file:write_file(filename:join(Public, ".well-known/apple-app-site-association"), Json),
        ok = file:write_file(filename:join(Public, ".env"), ~"private"),
        ok = file:write_file(filename:join(Public, ".well-known/.secret"), ~"private"),
        ok = file:make_symlink(Security, filename:join(Public, "alias.txt")),
        App = public_app(Dir, Public, #{}),
        ?assertMatch(#{body := Css}, at(App, get, "site.css", #{})),
        #{headers := Headers, body := Robots} = root_get(App, ~"/robots.txt", #{}),
        ?assertEqual(~"text/plain; charset=utf-8", maps:get(~"content-type", Headers)),
        Tag = maps:get(~"etag", Headers),
        ?assertMatch(#{status := 304, body := <<>>},
            root_get(App, ~"/robots.txt", #{~"if-none-match" => Tag})),
        ?assertMatch(#{status := 200, body := Robots},
            zev_web:handle(App, zev_web:request(head, ~"/robots.txt"))),
        ?assertMatch(#{status := 200}, root_get(App, ~"/.well-known/security.txt", #{})),
        #{headers := JsonHeaders, body := Compressed} = root_get(App,
            ~"/.well-known/apple-app-site-association", #{~"accept-encoding" => ~"gzip"}),
        ?assertEqual(~"application/json", maps:get(~"content-type", JsonHeaders)),
        ?assertEqual(Json, zlib:gunzip(Compressed)),
        lists:foreach(fun(Path) -> ?assertMatch(#{status := 404}, root_get(App, Path, #{})) end,
            [~"/.env", ~"/.well-known/.secret", ~"/alias.txt", ~"/missing.txt"]),
        Disabled = public_app(Dir, false, #{}),
        ?assertMatch(#{status := 404}, root_get(Disabled, ~"/robots.txt", #{})),
        ?assertMatch(#{body := Css}, at(Disabled, get, "site.css", #{})),
        ?assertError({invalid_option, static, public_directory, expected_path_or_false},
            public_app(Dir, <<>>, #{})),
        ?assertError({duplicate_route, ~"GET"}, zev_web:compile(
            [{get, ~"/robots.txt", fun(_) -> zev_http:text(~"dynamic") end}] ++
            zev_assets:routes(#{directory => Dir, prefix => ~"/assets",
                public_directory => Public, max_bytes => 16777216})))
    end).

public_budget_test() ->
    with_files(fun(Dir, Css) ->
        %% Keep the two directories disjoint, so each body is counted once.
        Static = filename:join(Dir, "static"), Public = filename:join(Dir, "public"),
        ok = file:make_dir(Static), ok = file:make_dir(Public),
        ok = file:write_file(filename:join(Static, "site.css"), Css),
        ok = file:write_file(filename:join(Public, "robots.txt"), ~"tail"),
        Limit = byte_size(Css) + 4,
        App = public_app(Static, Public, #{max_bytes => Limit}),
        #{headers := Headers, body := Css} = at(App, get, "site.css",
            #{~"accept-encoding" => ~"gzip"}),
        ?assertNot(maps:is_key(~"content-encoding", Headers)),
        ?assertMatch(#{body := ~"tail"}, root_get(App, ~"/robots.txt", #{})),
        TooSmall = Limit - 1,
        try public_app(Static, Public, #{max_bytes => TooSmall}) of
            _ -> ?assert(false)
        catch error:{static_size_limit, TooSmall}:Stack ->
            Message = zev_errors:format({error, {static_size_limit, TooSmall}, Stack}),
            ?assertNotEqual(nomatch, binary:match(Message, <<"public/robots.txt">>)),
            ?assertNotEqual(nomatch, binary:match(Message, <<"Needed: 4 bytes">>)),
            ?assertNotEqual(nomatch, binary:match(Message, <<"Remaining: 3 bytes">>))
        end
    end).

public_app(Dir, Public, Options) ->
    zev:compile(zev_test_hello_app, #{views => false, request_log => false,
        static => maps:merge(#{directory => Dir, public_directory => Public,
            prefix => ~"/assets"}, Options)}).

root_get(App, Path, Headers) ->
    zev_web:handle(App, zev_web:request(get, Path, #{headers => Headers})).

validators_test() ->
    with_files(fun(Dir, Body) ->
        App = app(Dir, #{}),
        #{headers := H, body := Body} = get(App, #{}),
        Tag = maps:get(<<"etag">>, H),
        ?assertEqual(<<"no-cache">>, maps:get(<<"cache-control">>, H)),
        ?assertNot(maps:is_key(<<"last-modified">>, H)),
        lists:foreach(fun(Value) ->
            ?assertMatch(#{status := 304, body := <<>>, headers := #{<<"etag">> := Tag}},
                get(App, #{<<"if-none-match">> => Value}))
        end, [Tag, <<"W/", Tag/binary>>, <<"\"other,tag\", ", Tag/binary>>, <<" \t* \t">>]),
        ?assertMatch(#{status := 200}, get(App, #{<<"if-none-match">> => <<"\"different\"">>})),
        ?assertMatch(#{status := 200}, get(App, #{<<"if-none-match">> => <<"\"", 255, "\"">>})),
        lists:foreach(fun(Value) ->
            ?assertMatch(#{status := 200}, get(App, #{<<"if-match">> => Value}))
        end, [Tag, <<"*">>, <<"\"other\", ", Tag/binary>>]),
        lists:foreach(fun(Value) ->
            ?assertMatch(#{status := 412, body := <<>>}, get(App, #{<<"if-match">> => Value,
                <<"if-none-match">> => Tag}))
        end, [<<"\"other\"">>, <<"W/", Tag/binary>>]),
        ?assertMatch(#{status := 304}, get(App, #{<<"if-match">> => Tag, <<"if-none-match">> => Tag})),
        lists:foreach(fun(Header) ->
            lists:foreach(fun(Value) ->
                ?assertMatch(#{status := 400}, get(App, #{Header => Value}))
            end, [<<>>, <<"unquoted">>, <<"*, \"tag\"">>, <<"\"unfinished">>])
        end, [<<"if-match">>, <<"if-none-match">>]),
        ?assertMatch(#{status := 200}, get(App, #{<<"if-modified-since">> => <<"Fri, 01 Jan 2100 00:00:00 GMT">>})),
        ?assertMatch(#{status := 404}, zev_web:handle(App, zev_web:request(get, <<"/assets/missing.css">>,
            #{headers => #{<<"if-none-match">> => <<"*">>}})))
    end).

negotiation_test() ->
    with_files(fun(Dir, Body) ->
        App = app(Dir, #{}),
        Identity = get(App, #{}),
        #{headers := GzipHeaders, body := Gzip} = get(App, #{<<"accept-encoding">> => <<"gzip">>}),
        ?assertEqual(Body, zlib:gunzip(Gzip)),
        IdentityTag = maps:get(<<"etag">>, maps:get(headers, Identity)),
        GzipTag = maps:get(<<"etag">>, GzipHeaders),
        ?assertNotEqual(IdentityTag, GzipTag),
        lists:foreach(fun(Value) ->
            ?assertMatch(#{status := 200, body := Gzip, headers := #{<<"content-encoding">> := <<"gzip">>}},
                get(App, #{<<"accept-encoding">> => Value}))
        end, [<<"GZIP">>, <<"br, gzip;q=0.5">>, <<"*">>, <<"gzip;q=0.2, identity;q=0.1">>,
              <<"*;q=0, gzip;q=1">>, <<"gzip, identity;q=0">>, <<"gzip;q=0.001">>]),
        lists:foreach(fun(Value) ->
            #{status := 200, headers := H, body := Body} = get(App, #{<<"accept-encoding">> => Value}),
            ?assertNot(maps:is_key(<<"content-encoding">>, H))
        end, [<<>>, <<"br">>, <<"gzip;q=0">>, <<"gzip;q=0, *;q=1">>,
              <<"gzip;q=0.1, identity;q=0.2">>, <<"gzip, gzip;q=0">>]),
        lists:foreach(fun(Value) ->
            ?assertMatch(#{status := 406}, get(App, #{<<"accept-encoding">> => Value}))
        end, [<<"*;q=0">>, <<"gzip;q=0, identity;q=0">>, <<"br, identity;q=0">>]),
        lists:foreach(fun(Value) ->
            ?assertMatch(#{status := 400}, get(App, #{<<"accept-encoding">> => Value}))
        end, [<<"gzip;q=2">>, <<"gzip;q=no">>, <<"gzip;level=9">>]),
        ?assertMatch(#{status := 200}, get(App, #{<<"accept-encoding">> => <<"gzip">>, <<"if-none-match">> => IdentityTag})),
        ?assertMatch(#{status := 304, headers := #{<<"etag">> := GzipTag, <<"vary">> := <<"Accept-Encoding">>}},
            get(App, #{<<"accept-encoding">> => <<"gzip">>, <<"if-none-match">> => <<"W/", GzipTag/binary>>})),
        ?assertMatch(#{status := 200}, get(App, #{<<"if-none-match">> => GzipTag}))
    end).

budget_and_opt_out_test() ->
    with_files(fun(Dir, Body) ->
        RawSize = byte_size(Body),
        CompressedSize = byte_size(zlib:gzip(Body)),
        lists:foreach(fun(Options) ->
            App = app(Dir, Options),
            ?assertMatch(#{status := 200, body := Body}, get(App, #{<<"accept-encoding">> => <<"gzip">>})),
            ?assertMatch(#{status := 406}, get(App, #{<<"accept-encoding">> => <<"gzip, identity;q=0">>}))
        end, [#{compress => false}, #{max_bytes => RawSize}, #{max_bytes => RawSize + CompressedSize - 1}]),
        Full = app(Dir, #{max_bytes => RawSize + CompressedSize}),
        ?assertMatch(#{headers := #{<<"content-encoding">> := <<"gzip">>}}, get(Full, #{<<"accept-encoding">> => <<"gzip">>})),
        TooSmall = RawSize - 1,
        ?assertError({static_size_limit, TooSmall}, app(Dir, #{max_bytes => TooSmall})),
        %% A later original file reserves space before the first gzip variant.
        ok = file:write_file(filename:join(Dir, "z.txt"), <<"tail">>),
        Limited = app(Dir, #{max_bytes => RawSize + 4}),
        ?assertMatch(#{body := Body}, get(Limited, #{<<"accept-encoding">> => <<"gzip">>})),
        ?assertError({invalid_option, static, compress, expected_boolean}, zev:config(zev_test_hello_app, #{static => #{compress => gzip}})),
        Disabled = zev:compile(zev_test_hello_app, #{views => false, static => false}),
        ?assertMatch(#{status := 404}, get(Disabled, #{}))
    end).

mime_and_compression_eligibility_test() ->
    with_files(fun(Dir, Body) ->
        Random = crypto:strong_rand_bytes(4096),
        ok = file:write_file(filename:join(Dir, "random.js"), Random),
        ok = file:write_file(filename:join(Dir, "tiny.css"), <<"body{}">>),
        Types = [{"module.mjs", <<"text/javascript; charset=utf-8">>, true},
                 {"manifest.webmanifest", ~"application/manifest+json", true},
                 {"sitemap.xml", ~"application/xml", true},
                 {"site.js.map", ~"application/json", true},
                 {"document.pdf", ~"application/pdf", false},
                 {"video.mp4", ~"video/mp4", false}, {"video.webm", ~"video/webm", false},
                 {"audio.mp3", ~"audio/mpeg", false}, {"module.wasm", ~"application/wasm", false},
                 {"photo.avif", <<"image/avif">>, false}, {"font.woff", <<"font/woff">>, false},
                 {"font.woff2", <<"font/woff2">>, false}, {"font.ttf", <<"font/ttf">>, false},
                 {"font.otf", <<"font/otf">>, false}, {"archive.gz", <<"application/octet-stream">>, false}],
        lists:foreach(fun({Name, _, _}) -> ok = file:write_file(filename:join(Dir, Name), Body) end, Types),
        App = app(Dir, #{}),
        lists:foreach(fun({Name, Type, Compress}) ->
            ?assertMatch(#{status := 200, body := Body, headers := #{<<"content-type">> := Type}},
                at(App, get, Name, #{})),
            Request = #{<<"accept-encoding">> => <<"gzip">>},
            #{status := 200, headers := H, body := Served} = at(App, get, Name, Request),
            ?assertEqual(Type, maps:get(<<"content-type">>, H)),
            ?assertEqual(<<"nosniff">>, maps:get(<<"x-content-type-options">>, H)),
            ?assertEqual(Compress, maps:is_key(<<"content-encoding">>, H)),
            case Compress of
                true ->
                    ?assertEqual(<<"gzip">>, maps:get(<<"content-encoding">>, H)),
                    ?assertEqual(Body, zlib:gunzip(Served));
                false -> ?assertEqual(Body, Served)
            end
        end, Types),
        lists:foreach(fun(Name) ->
            #{headers := H} = at(App, get, Name, #{<<"accept-encoding">> => <<"gzip">>}),
            ?assertNot(maps:is_key(<<"content-encoding">>, H))
        end, ["random.js", "tiny.css"])
    end).

file_names_test() ->
    with_files(fun(Dir, Body) ->
        ok = file:write_file(filename:join(Dir, "icon@2x.png"), Body),
        App = app(Dir, #{}),
        lists:foreach(fun(Path) ->
            ?assertMatch(#{status := 200, body := Body, headers := #{<<"content-type">> := <<"image/png">>}},
                zev_web:handle(App, zev_web:request(get, Path, #{})))
        end, [<<"/assets/icon@2x.png">>, <<"/assets/icon%402x.png">>]),
        ok = file:write_file(filename:join(Dir, "bad name.css"), Body),
        try app(Dir, #{}) of
            _ -> ?assert(false)
        catch error:{invalid_static_name, <<"bad name.css">>} = Reason:Stack ->
            Message = lists:flatten(io_lib:format("~ts", [erl_error:format_exception(error, Reason, Stack)])),
            ?assertNotEqual(nomatch, string:find(Message, filename:join(Dir, "bad name.css"))),
            ?assertNotEqual(nomatch, string:find(Message, "\" \"")),
            ?assertNotEqual(nomatch, string:find(Message, "letters, digits"))
        end
    end).

socket_reload_and_vary_test() ->
    with_files(fun(Dir, Original) ->
        Manifest = <<"{\"name\":\"", (binary:copy(<<"Live directory ">>, 100))/binary, "\"}">>,
        ok = file:write_file(filename:join(Dir, "manifest.webmanifest"), Manifest),
        Origin = <<"https://example.test">>,
        {ok, _} = zev:start(zev_test_hello_app, #{port => 0, views => false, request_log => false,
            static => #{directory => Dir, prefix => <<"/nested/assets">>}, cors => #{origins => [Origin]}}),
        Port = zev:port(zev_test_hello_app),
        try
            Base = #{<<"origin">> => Origin, <<"accept-encoding">> => <<"gzip">>},
            ManifestPath = ~"/nested/assets/manifest.webmanifest",
            {200, ManifestH, ManifestBody} = wire(Port, <<"GET">>, ManifestPath, Base),
            ?assertEqual(~"application/manifest+json", maps:get(<<"content-type">>, ManifestH)),
            ?assertEqual(<<"gzip">>, maps:get(<<"content-encoding">>, ManifestH)),
            ?assertEqual(Manifest, zlib:gunzip(ManifestBody)),
            {200, ManifestHeadH, <<>>} = wire(Port, <<"HEAD">>, ManifestPath, Base),
            ?assertEqual(maps:remove(<<"date">>, ManifestH), maps:remove(<<"date">>, ManifestHeadH)),
            ManifestTag = maps:get(<<"etag">>, ManifestH),
            ?assertMatch({304, _, <<>>}, wire(Port, <<"GET">>, ManifestPath,
                Base#{<<"if-none-match">> => ManifestTag})),
            {200, H, Body} = wire(Port, <<"GET">>, Base),
            ?assertEqual(Original, zlib:gunzip(Body)),
            ?assertEqual([<<"accept-encoding">>, <<"origin">>], lists:sort(
                cow_http_hd:parse_vary(maps:get(<<"vary">>, H)))),
            Tag = maps:get(<<"etag">>, H),
            lists:foreach(fun({Headers, Expected}) ->
                {Expected, GetH, GetBody} = wire(Port, <<"GET">>, Headers),
                {Expected, HeadH, <<>>} = wire(Port, <<"HEAD">>, Headers),
                ?assertEqual(maps:remove(<<"date">>, GetH), maps:remove(<<"date">>, HeadH)),
                case Expected of
                    200 -> ?assertEqual(integer_to_binary(byte_size(GetBody)), maps:get(<<"content-length">>, HeadH));
                    _ -> ?assertEqual(<<>>, GetBody)
                end
            end, [{Base, 200}, {Base#{<<"if-none-match">> => Tag}, 304},
                  {Base#{<<"if-match">> => <<"\"other\"">>}, 412},
                  {Base#{<<"accept-encoding">> => <<"*;q=0">>}, 406}]),
            File = filename:join(Dir, "site.css"),
            {ok, Info} = file:read_file_info(File),
            Changed = binary:replace(Original, <<"red">>, <<"tan">>, [global]),
            ok = file:write_file(File, Changed),
            ok = file:write_file_info(File, #file_info{mtime = Info#file_info.mtime}),
            ok = zev:reload_resources(zev_test_hello_app),
            {200, ChangedH, ChangedBody} = wire(Port, <<"GET">>, Base#{<<"if-none-match">> => Tag}),
            ?assertEqual(Changed, zlib:gunzip(ChangedBody)),
            ChangedTag = maps:get(<<"etag">>, ChangedH),
            ?assertNotEqual(Tag, ChangedTag),
            Invalid = filename:join(Dir, "bad name.css"),
            ok = file:write_file(Invalid, <<"bad">>),
            ?assertMatch({error, _}, zev:reload_resources(zev_test_hello_app)),
            ?assertMatch({304, _, <<>>}, wire(Port, <<"GET">>, Base#{<<"if-none-match">> => ChangedTag})),
            ok = file:delete(Invalid),
            ok = file:delete(File),
            ok = zev:reload_resources(zev_test_hello_app),
            ?assertMatch({404, _, _}, wire(Port, <<"GET">>, Base#{<<"if-none-match">> => <<"*">>}))
        after zev:stop(zev_test_hello_app)
        end
    end).

with_files(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-assets-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    Body = binary:copy(<<"body { color: red; }\n">>, 100),
    ok = file:write_file(filename:join(Dir, "site.css"), Body),
    try Fun(Dir, Body) after file:del_dir_r(Dir) end.

app(Dir, Options) ->
    zev:compile(zev_test_hello_app, #{views => false, request_log => false,
        static => maps:merge(#{directory => Dir, prefix => <<"/assets">>}, Options)}).
get(App, Headers) -> at(App, get, "site.css", Headers).
at(App, Method, Name, Headers) ->
    zev_web:handle(App, zev_web:request(Method, list_to_binary("/assets/" ++ Name), #{headers => Headers})).

wire(Port, Method, Headers) ->
    wire(Port, Method, <<"/nested/assets/site.css">>, Headers).

wire(Port, Method, Path, Headers) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 2000),
    try
        ok = gen_tcp:send(Socket, [Method, <<" ">>, Path, <<" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n">>,
            [[K, <<": ">>, V, <<"\r\n">>] || {K, V} <- maps:to_list(Headers)], <<"\r\n">>]),
        [Head, Body] = binary:split(receive_all(Socket, []), <<"\r\n\r\n">>),
        [Status | Lines] = binary:split(Head, <<"\r\n">>, [global]),
        [_, Code | _] = binary:split(Status, <<" ">>, [global]),
        Parsed = maps:from_list([begin [K, V] = binary:split(L, <<": ">>), {K, V} end || L <- Lines]),
        {binary_to_integer(Code), Parsed, Body}
    after gen_tcp:close(Socket)
    end.
receive_all(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 2000) of
        {ok, Data} -> receive_all(Socket, [Data | Acc]);
        {error, closed} -> iolist_to_binary(lists:reverse(Acc))
    end.
