-module(zev_asset_manifest_tests).
-include_lib("eunit/include/eunit.hrl").

golden_test() ->
    %% JSON.stringify of the sorted canonical array in the esbuild recipe has
    %% this SHA-256. Values are fixed to detect cross-language format drift.
    M = zev_asset_manifest:decode(golden()),
    ?assertEqual(~"6fca987a8c69bc625afe4758f52bd63f90797dfce76a01df0b14dd3b69560df5",
        zev_asset_manifest:build(M)),
    ?assertEqual(M, zev_asset_manifest:create(zev_asset_manifest:entries(M), zev_asset_manifest:files(M))),
    ?assertEqual(M, zev_asset_manifest:decode(zev_asset_manifest:encode(M))),
    ?assertEqual(M, zev_asset_manifest:decode(<<" \r\n", (golden())/binary, "\t ">>)),
    ?assertEqual(11, maps:get(bytes, maps:get(~"app.js", zev_asset_manifest:files(M)))).

strict_json_test_() ->
    Original = golden(),
    Mutations = [
        replace(Original, ~B|"version":1|, ~B|"version":2|),
        replace(Original, ~B|"version":1|, ~B|"version":1.0|),
        replace(Original, ~B|"version":1|, ~B|"version":1,"extra":true|),
        replace(Original, ~B|"version":1|, ~B|"version":1,"version":1|),
        replace(Original, ~B|"entries":{|, ~B|"entries":{"app_js":"app.js",|),
        replace(Original, ~B|"files":{|, ~B|"files":{"app.js":{},|),
        replace(Original, ~B|"bytes":11|, ~B|"bytes":11,"bytes":11|),
        replace(Original, ~B|"bytes":11|, ~B|"bytes":"11"|),
        replace(Original, ~B|"bytes":11|, ~B|"bytes":-1|),
        replace(Original, ~B|"bytes":11|, ~B|"bytes":11.0|),
        replace(Original, ~B|"bytes":11|, ~B|"bytes":9007199254740992|),
        replace(Original, ~B|"bytes":11|, ~B|"bytes":11,"encoding":"gzip"|),
        replace(Original, ~B|"entries":{|, ~B|"entries":[] ,"unused":{|),
        replace(Original, ~B|"files":{|, ~B|"files":null,"unused":{|),
        replace(Original, ~"6fca987", ~"7fca987"),
        replace(Original, ~"8e609bb", ~"8E609bb"),
        replace(Original, ~B|"app_js":"app.js"|, ~B|"app_js":"missing.js"|),
        replace(Original, ~B|"app_js":"app.js"|, ~B|"app_js":false|),
        ~"{}", ~"[]", ~"null", ~"not json", <<Original/binary, "{}">>,
        binary:part(Original, 0, byte_size(Original) - 2)
    ],
    [?_assertException(error, {invalid_asset_manifest, _}, zev_asset_manifest:decode(B)) || B <- Mutations].

path_test_() ->
    Bad = [~"", ~"/app.js", ~"../app.js", ~"a/../app.js", ~".app.js", ~"a/.hidden/app.js",
        ~"a//app.js", ~"a\\app.js", ~"app.js?x=1", ~"app.js#fragment", ~"%61pp.js", ~"a/",
        ~"a@2x.png", ~"é.js", <<"a", 0, ".js">>],
    [?_assertException(error, {invalid_asset_manifest, {invalid_path, P}},
        zev_asset_manifest:create(#{}, #{P => metadata(<<>>)})) || P <- Bad].

alias_test_() ->
    [?_assertException(error, {invalid_asset_manifest, {invalid_alias, Alias}},
        zev_asset_manifest:create(#{Alias => ~"app.js"}, #{~"app.js" => metadata(<<>>)})) ||
        Alias <- [~"", ~"App", ~"1app", ~"app.js", ~"app-js", app_js, ~"é"]].

trailing_newline_test_() ->
    Raw = json:decode(golden()),
    #{sha256 := Hash} = Meta = metadata(<<>>),
    lists:flatmap(fun(Suffix) ->
        Alias = <<"app_js", Suffix/binary>>, Path = <<"app.js", Suffix/binary>>,
        BadAlias = iolist_to_binary(json:encode(Raw#{~"entries" => #{Alias => ~"app.js"}})),
        BadPath = iolist_to_binary(json:encode(Raw#{~"files" =>
            #{Path => #{~"sha256" => Hash, ~"bytes" => 0}}})),
        [?_assertError({invalid_asset_manifest, {invalid_alias, Alias}},
             zev_asset_manifest:create(#{Alias => ~"app.js"}, #{~"app.js" => Meta})),
         ?_assertError({invalid_asset_manifest, {invalid_alias, Alias}},
             zev_asset_manifest:decode(BadAlias)),
         ?_assertError({invalid_asset_manifest, {invalid_path, Path}},
             zev_asset_manifest:create(#{}, #{Path => Meta})),
         ?_assertError({invalid_asset_manifest, {invalid_path, Path}},
             zev_asset_manifest:decode(BadPath)),
         ?_assertError({invalid_asset_manifest, {invalid_hash, ~"app.js"}},
             zev_asset_manifest:create(#{}, #{~"app.js" => Meta#{sha256 => <<Hash/binary, Suffix/binary>>}}))] ++
         [?_assertError({invalid_asset_manifest, invalid_base}, zev_asset_manifest:validate_base(Base)) ||
             Base <- [<<"/static", Suffix/binary>>, <<"https://cdn.example/assets", Suffix/binary>>,
                 <<"https://cdn.example", Suffix/binary>>]]
    end, [~"\n", ~"\r\n"]).

limits_test() ->
    ?assertError({invalid_asset_manifest, input_limit}, zev_asset_manifest:decode(binary:copy(~" ", 1048577))),
    ?assertError({invalid_asset_manifest, expected_binary}, zev_asset_manifest:decode("{}")),
    Files = maps:from_list([{integer_to_binary(N), metadata(<<>>)} || N <- lists:seq(1, 4097)]),
    ?assertError({invalid_asset_manifest, file_limit}, zev_asset_manifest:create(#{}, Files)),
    Entries = maps:from_list([{<<"a", (integer_to_binary(N))/binary>>, ~"app.js"} || N <- lists:seq(1, 257)]),
    ?assertError({invalid_asset_manifest, entry_limit},
        zev_asset_manifest:create(Entries, #{~"app.js" => metadata(<<>>)})),
    ?assertError({invalid_asset_manifest, input_limit},
        zev_asset_manifest:create(#{}, #{binary:copy(~"a", 1048576) => metadata(<<>>)})).

urls_test() ->
    M = zev_asset_manifest:decode(golden()), Build = zev_asset_manifest:build(M),
    Expected = <<"/nested/assets/", Build/binary, "/app.js">>,
    ?assertEqual(Expected, zev_asset_manifest:url(M, ~"app_js", ~"/nested/assets")),
    ?assertEqual(Expected, maps:get(~"app_js", zev_asset_manifest:urls(M, ~"/nested/assets"))),
    ?assertEqual(<<"/", Build/binary, "/app.js">>, zev_asset_manifest:url(M, ~"app_js", ~"/")),
    ?assertEqual(<<"https://cdn.example/", Build/binary, "/app.js">>,
        zev_asset_manifest:url(M, ~"app_js", ~"https://cdn.example/")),
    ?assertError({unknown_asset, ~"missing"}, zev_asset_manifest:url(M, ~"missing", ~"/static")).

base_test_() ->
    Good = [~"/", ~"/static", ~"/nested/assets", ~"/v1.0/assets", ~"https://cdn.example",
        ~"https://cdn.example/", ~"https://cdn.example:8443/assets", ~"http://localhost:8080/assets", ~"http://LOCALHOST/static",
        ~"http://127.0.0.1:8080/static", ~"http://127.2.3.4/static", ~"http://[::1]:8080/assets",
        ~"https://[2001:db8::1]/assets"],
    Bad = [~"", ~"static", ~"//cdn.example/static", ~"/static/", ~"/static//x", ~"/.hidden", ~"/a/../b",
        ~"/static?x=1", ~"/static#x", ~"/a%2fb", ~"/a\\b", ~"http://example.com/static",
        ~"http://localhost.example/static", ~"https://user:pass@example.com/static",
        ~"https://example.com?x=1", ~"https://example.com#x", ~"https://example.com:0/static",
        ~"https://example.com:65536/static", ~"HTTPS://example.com/static", ~"https://example.com//static",
        ~"https://example.com/a/../b", ~"https://exa mple.com/static", ~"https://a..b/static"],
    [?_assertEqual(ok, zev_asset_manifest:validate_base(B)) || B <- Good] ++
        [?_assertException(error, {invalid_asset_manifest, _}, zev_asset_manifest:validate_base(B)) || B <- Bad].

chunked_verify_test() -> temporary(fun(Root) ->
    Body = binary:copy(~"abc", 50000),
    Path = ~"app.js",
    Hash = binary:encode_hex(crypto:hash(sha256, Body), lowercase),
    M = zev_asset_manifest:create(#{~"app" => Path},
        #{Path => #{sha256 => Hash, bytes => byte_size(Body)}}),
    ok = file:make_dir(filename:join(Root, "empty")),
    File = filename:join(Root, Path),
    write(File, Body),
    ?assertEqual(ok, zev_asset_manifest:verify(M, Root)),
    write(File, <<(binary:part(Body, 0, byte_size(Body) - 1))/binary, "x">>),
    ?assertError({invalid_asset_manifest, {hash_mismatch, Path}}, zev_asset_manifest:verify(M, Root))
end).

verify_test() -> temporary(fun(Root) ->
    M = zev_asset_manifest:decode(golden()),
    write(filename:join(Root, "app.js"), ~"export {};\n"),
    write(filename:join(Root, "media/icon.svg"), ~"<svg/>"),
    ?assertEqual(ok, zev_asset_manifest:verify(M, Root)),
    write(filename:join(Root, "app.js"), ~"export {}!\n"),
    ?assertError({invalid_asset_manifest, {hash_mismatch, ~"app.js"}}, zev_asset_manifest:verify(M, Root)),
    write(filename:join(Root, "app.js"), ~"changed"),
    ?assertError({invalid_asset_manifest, {size_mismatch, ~"app.js"}}, zev_asset_manifest:verify(M, Root)),
    write(filename:join(Root, "app.js"), ~"export {};\n"),
    write(filename:join(Root, "extra.js"), <<>>),
    ?assertError({invalid_asset_manifest, {unexpected_file, ~"extra.js"}}, zev_asset_manifest:verify(M, Root)),
    ok = file:delete(filename:join(Root, "extra.js")),
    ok = file:delete(filename:join(Root, "media/icon.svg")),
    ?assertError({invalid_asset_manifest, inventory_mismatch}, zev_asset_manifest:verify(M, Root))
end).

%% Verification is an integrity check: a file the manifest does not list fails
%% it by name, and a hidden file such as Finder's .DS_Store counts.
unexpected_file_test() -> temporary(fun(Root) ->
    M = zev_asset_manifest:decode(golden()),
    write(filename:join(Root, "app.js"), ~"export {};\n"),
    write(filename:join(Root, "media/icon.svg"), ~"<svg/>"),
    lists:foreach(fun(Name) ->
        write(filename:join(Root, Name), ~"junk"),
        ?assertError({invalid_asset_manifest, {unexpected_file, Name}}, zev_asset_manifest:verify(M, Root)),
        ok = file:delete(filename:join(Root, Name))
    end, [~".DS_Store", ~"media/.DS_Store", ~"media/Thumbs.db", ~"media/icon copy.svg", ~"app.js.map"]),
    lists:foreach(fun(Name) ->
        ok = file:make_dir(filename:join(Root, Name)),
        ?assertError({invalid_asset_manifest, {unexpected_file, Name}}, zev_asset_manifest:verify(M, Root)),
        ok = file:del_dir(filename:join(Root, Name))
    end, [~".git", ~"media/.cache"]),
    ?assertEqual(ok, zev_asset_manifest:verify(M, Root))
end).

%% The first unlisted file ends the walk: a directory far larger than the
%% manifest is not listed and examined in full before verification fails.
unexpected_file_stops_walk_test() -> temporary(fun(Root) ->
    M = zev_asset_manifest:decode(golden()),
    write(filename:join(Root, "app.js"), ~"export {};\n"),
    write(filename:join(Root, "media/icon.svg"), ~"<svg/>"),
    Extra = 500,
    [write(filename:join([Root, "cache", integer_to_list(N)]), <<>>) || N <- lists:seq(1, Extra)],
    Examined = {file, read_link_info, 1},
    _ = erlang:trace_pattern(Examined, true, [call_count]),
    try
        ?assertError({invalid_asset_manifest, {unexpected_file, <<"cache/", _/binary>>}},
            zev_asset_manifest:verify(M, Root)),
        {call_count, Count} = erlang:trace_info(Examined, call_count),
        ?assert(Count < Extra div 10)
    after erlang:trace_pattern(Examined, false, [call_count])
    end
end).

symlink_test() -> temporary(fun(Root) ->
    Directory = filename:join(Root, "build"), ok = file:make_dir(Directory),
    write(filename:join(Root, "outside.js"), ~"same"),
    M = zev_asset_manifest:create(#{~"app" => ~"app.js"}, #{~"app.js" => metadata(~"same")}),
    ok = file:make_symlink(filename:join(Root, "outside.js"), filename:join(Directory, "app.js")),
    ?assertError({invalid_asset_manifest, {unsupported_file, ~"app.js"}}, zev_asset_manifest:verify(M, Directory)),
    ok = file:delete(filename:join(Directory, "app.js")),
    ok = file:make_symlink(Root, filename:join(Directory, "media")),
    ?assertError({invalid_asset_manifest, {unsupported_file, ~"media"}}, zev_asset_manifest:verify(M, Directory)),
    Link = filename:join(Root, "build-link"), ok = file:make_symlink(Directory, Link),
    ?assertError({invalid_asset_manifest, {not_directory, Link}}, zev_asset_manifest:verify(M, Link))
end).

golden() ->
    %% Rebar copies test data beside the test beam in both standalone and umbrella builds.
    Candidates = [filename:join([filename:dirname(?FILE), "fixtures", "golden.json"]),
        filename:join([filename:dirname(code:which(?MODULE)), "fixtures", "golden.json"])],
    [Path | _] = [P || P <- Candidates, filelib:is_regular(P)],
    {ok, Binary} = file:read_file(Path), Binary.
metadata(Body) -> #{sha256 => binary:encode_hex(crypto:hash(sha256, Body), lowercase), bytes => byte_size(Body)}.
replace(B, From, To) -> binary:replace(B, From, To).
write(Path, Body) -> ok = filelib:ensure_dir(Path), ok = file:write_file(Path, Body).
temporary(Fun) ->
    Temporary = case os:getenv("TMPDIR") of false -> "/tmp"; Value -> Value end,
    Root = filename:join(Temporary, "zev-manifest-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Root),
    try Fun(Root) after file:del_dir_r(Root) end.

decode_reasons_test() ->
    lists:foreach(fun({Input, Reason}) ->
        ?assertError({invalid_asset_manifest, Reason}, zev_asset_manifest:decode(Input))
    end, [{~"[", invalid_json}, {<<255>>, invalid_json}, {~"[]", expected_object},
          {~B|{"version":1e999}|, invalid_json}, {~"-1e999", invalid_json},
          {~"null", expected_object}, {~B|{"x":1,"x":2}|, {duplicate_field, ~"x"}}]).
