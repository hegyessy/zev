-module(zev_content_tests).
-include_lib("eunit/include/eunit.hrl").

sources() -> #{
    <<"one">> => #{title => <<"One">>, date => <<"2026-10-01">>},
    <<"two">> => #{slug => <<"custom">>, title => <<"<Two>">>, date => <<"2026-10-04">>},
    <<"draft">> => #{draft => true}}.
load(Sources) -> zev_content:load("unused", #{prefix => <<"posts/">>,
    renderer => {zev_content_fixture, Sources}}).
ctx(Loaded, Slug) -> #{params => #{<<"entry">> => Slug}, state => #{},
    request => #{method => <<"GET">>, path => <<"/journal/", Slug/binary, "/">>},
    view => #{engine => articles, layout => zev_content_fixture,
        engines => #{articles => {zev_content, Loaded}}}}.

parameter_pages_test() ->
    Loaded = load(sources()),
    Handler = zev_content:page(<<"entry">>, #{engine => articles,
        data => #{visitor => <<"<Ada>">>}}),
    ?assertEqual([<<"custom">>, <<"one">>], lists:sort(zev_content:templates(Loaded))),
    #{status := 200, body := Body} = Handler(ctx(Loaded, <<"custom">>)),
    ?assertEqual(<<"<layout><title>&lt;Two&gt;</title><article>two&lt;Ada&gt;</article></layout>">>,
        iolist_to_binary(Body)),
    [ ?assertMatch(#{status := 404}, Handler(ctx(Loaded, Slug))) ||
        Slug <- [<<"missing">>, <<"draft">>, <<"two">>, <<"secret">>, <<"../layout">>]],
    Fixed = zev_view:page(<<"one">>, #{engine => articles, layout => false}),
    ?assertEqual(<<"<article>one</article>">>, iolist_to_binary(maps:get(body, Fixed(ctx(Loaded, <<>>))))),
    Override = zev_view:page(<<"one">>, #{engine => articles, data => #{title => <<"Override">>}}),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(maps:get(body,
        Override(ctx(Loaded, <<>>)))), <<"<title>Override</title>">>)).

publication_validation_test() ->
    ?assertError({duplicate_content_slug, <<"one">>, <<"one">>, <<"two">>},
        load((sources())#{<<"two">> => #{slug => <<"one">>}})),
    [ ?assertError({invalid_content_slug, <<"one">>, Slug},
        load(#{<<"one">> => #{slug => Slug}})) ||
        Slug <- [<<>>, <<"..">>, <<"one/two">>, <<"x%20y">>, <<"two words">>, <<255>>, 3]],
    ?assertError({invalid_option, content, prefix, expected_namespace_prefix}, zev_content:load("unused",
        #{prefix => <<>>, renderer => {zev_content_fixture, #{}}})),
    Loaded = load(#{<<"café"/utf8>> => #{}}),
    ?assertEqual([<<"café"/utf8>>], zev_content:templates(Loaded)).

load_option_errors_test() ->
    ?assertError({invalid_option, content, renderer, required}, zev_content:load("unused", #{})),
    ?assertEqual([], zev_content:templates(
        zev_content:load("unused", #{renderer => {zev_content_fixture, #{}}}))),
    Secret = <<"secret-content-option">>,
    Base = #{renderer => {zev_content_fixture, #{}}, prefix => <<"posts/">>},
    Cases = [{Secret, options, expected_map},
        {Base#{renderer => {zev_content_fixture, Secret}}, renderer, expected_renderer_registration},
        {Base#{max_asset_bytes => Secret}, max_asset_bytes, expected_positive_integer},
        {Base#{prefix => Secret}, prefix, expected_namespace_prefix},
        {Base#{zeta => Secret, alpha => Secret}, options, {unknown_keys, [alpha, zeta]}}],
    [try zev_content:load("unused", Options) of _ -> error(expected_exception)
     catch error:Reason:Stack ->
        ?assertEqual({invalid_option, content, Key, Expected}, Reason),
        ?assertEqual(nomatch, binary:match(term_to_binary({Reason, Stack}), Secret))
     end || {Options, Key, Expected} <- Cases].

article_snapshot_test() ->
    Old = load(sources()),
    {ok, Article} = zev_content:find(Old, ~"one"),
    ?assertEqual({ok, Article}, zev_content:find(ctx(Old, <<>>), articles, ~"one")),
    ?assertMatch(#{title := ~"One", slug := ~"one", template := ~"one",
        metadata := #{title := ~"One"}}, Article),
    ?assertNot(maps:is_key(attributes, Article)),
    ?assertEqual(not_found, zev_content:find(Old, ~"draft")),
    ?assertMatch({ok, #{data := [_, _]}}, zev_content:list(Old, #{filter => #{draft => false}})),
    ?assertMatch({ok, #{data := [#{slug := ~"custom"}], meta := #{has_more := true}}},
        zev_content:list(Old, #{sort => [{date, desc}], limit => 1})),
    ?assertMatch({ok, #{data := [Article], meta := #{has_more := false}}},
        zev_content:list(Old, #{filter => #{title => ~"One"}})),
    New = load(maps:remove(~"one", sources())),
    ?assertEqual(not_found, zev_content:find(New, ~"one")),
    ?assertEqual({ok, Article}, zev_content:find(Old, ~"one")).

listing_options_test() ->
    Loaded = load(maps:from_list([{integer_to_binary(N), #{}} || N <- lists:seq(1, 101)])),
    {ok, #{data := Rows, meta := #{has_more := true}}} = zev_content:list(Loaded, #{}),
    ?assertEqual(25, length(Rows)),
    {ok, #{data := More, meta := #{has_more := true}}} = zev_content:list(Loaded, #{limit => 100}),
    ?assertEqual(100, length(More)),
    ?assertMatch({ok, #{data := [_], meta := #{has_more := false}}},
        zev_content:list(Loaded, #{offset => 100})),
    ?assertMatch({ok, #{data := [], meta := #{has_more := false}}},
        zev_content:list(Loaded, #{offset => 500})),
    [?assertError({invalid_option, content, Key, Reason}, zev_content:list(Loaded, Options)) ||
        {Options, Key, Reason} <- [
            {#{limit => 101}, limit, expected_1_to_100},
            {#{offset => -1}, offset, expected_nonnegative_integer},
            {#{tag => 7}, tag, expected_text},
            {#{filter => #{titel => ~"Tea"}}, filter, unknown_field},
            {#{sort => [{titel, desc}]}, sort, unknown_field},
            {#{filter => #{~"title" => ~"Tea"}}, filter, expected_atom_keys},
            {#{sort => [{date, asc}, {date, desc}]}, sort, duplicate_field},
            {#{sort => [{title, wrong}]}, sort, invalid},
            {#{search => #{}}, options, {unknown_keys, [search]}}]].

bundle_assets_and_snapshots_test() ->
    with_directory(fun(Root) ->
        Dir = filename:join(Root, "posts"),
        Photo = filename:join([Dir, "trip", "photo-1.jpg"]),
        ok = filelib:ensure_dir(Photo), ok = file:write_file(Photo, <<"first image">>),
        [ok = file:write_file(filename:join([Dir, "trip", Name]), <<"private">>) ||
            Name <- ["trip.md", "notes.txt", "script.svg", ".hidden.png"]],
        ok = file:make_symlink(Photo, filename:join([Dir, "trip", "link.jpg"])),
        Sources = #{<<"trip/trip">> => #{slug => <<"my-trip">>}},
        Options = #{prefix => <<"posts/">>, renderer => {zev_content_fixture,
            #{directory => Dir, sources => Sources}}},
        Old = zev_content:load(Root, Options),
        Handler = zev_content:asset(<<"entry">>, <<"image">>, #{engine => articles}),
        Get = fun(Loaded, Slug, Name) -> Handler((ctx(Loaded, Slug))#{
            params => #{<<"entry">> => Slug, <<"image">> => Name}}) end,
        ?assertMatch(#{status := 200, body := <<"first image">>, headers := #{
            <<"content-type">> := <<"image/jpeg">>, <<"cache-control">> := <<"no-cache">>}},
            Get(Old, <<"my-trip">>, <<"photo-1.jpg">>)),
        #{headers := #{~"etag" := Tag}} = Get(Old, ~"my-trip", ~"photo-1.jpg"),
        Conditional = fun(Method, Value) ->
            Handler((ctx(Old, ~"my-trip"))#{
                params => #{~"entry" => ~"my-trip", ~"image" => ~"photo-1.jpg"},
                request => #{method => Method, headers => #{~"if-none-match" => Value}}})
        end,
        ?assertMatch(#{status := 304, body := <<>>, headers := #{~"etag" := Tag}},
            Conditional(~"GET", <<"W/", Tag/binary>>)),
        ?assertMatch(#{status := 304}, Conditional(~"HEAD", ~"*")),
        ?assertMatch(#{status := 200}, Conditional(~"GET", ~"old")),
        [ ?assertMatch(#{status := 404}, Get(Old, <<"my-trip">>, Name)) ||
            Name <- [<<"trip.md">>, <<"notes.txt">>, <<"script.svg">>, <<"link.jpg">>,
                     <<".hidden.png">>, <<"../photo-1.jpg">>]],
        ?assertMatch(#{status := 404}, Get(Old, <<"trip">>, <<"photo-1.jpg">>)),
        ok = file:write_file(Photo, <<"second image">>),
        New = zev_content:load(Root, Options),
        ?assertMatch(#{body := <<"first image">>}, Get(Old, <<"my-trip">>, <<"photo-1.jpg">>)),
        ?assertMatch(#{body := <<"second image">>}, Get(New, <<"my-trip">>, <<"photo-1.jpg">>)),
        ?assertError({content_asset_size_limit, <<"trip/photo-1.jpg">>, 1},
            zev_content:load(Root, Options#{max_asset_bytes => 1})),
        Draft = zev_content:load(Root, Options#{renderer => {zev_content_fixture,
            #{<<"trip/trip">> => #{slug => <<"my-trip">>, draft => true}}}}),
        ?assertMatch(#{status := 404}, Get(Draft, <<"my-trip">>, <<"photo-1.jpg">>)),
        ok = file:delete(Photo),
        Removed = zev_content:load(Root, Options),
        ?assertMatch(#{status := 404}, Get(Removed, <<"my-trip">>, <<"photo-1.jpg">>)),
        ?assertMatch(#{body := <<"first image">>}, Get(Old, <<"my-trip">>, <<"photo-1.jpg">>))
    end).

bundle_conventions_test() ->
    ?assertEqual([<<"trip">>], zev_content:templates(load(#{<<"trip/trip">> => #{}}))),
    ?assertEqual([<<"trip">>], zev_content:templates(load(#{<<"trip/index">> => #{}}))),
    ?assertEqual([<<"trip">>], zev_content:templates(load(#{<<"news/trip/index">> => #{}}))),
    ?assertError({ambiguous_content_bundle, <<"trip">>, <<"trip/index">>, <<"trip/trip">>},
        load(#{<<"trip/index">> => #{}, <<"trip/trip">> => #{draft => true}})),
    ?assertError({invalid_content_bundle, <<"trip/other">>}, load(#{<<"trip/other">> => #{}})),
    ?assertError({duplicate_content_slug, <<"trip">>, <<"trip">>, <<"trip/index">>},
        load(#{<<"trip">> => #{}, <<"trip/index">> => #{}})).

canonical_route_test() ->
    Options = #{engine => articles}, Loaded = load(sources()),
    [{get, <<"/journal/:entry">>, Page}, {get, <<"/journal/:entry/">>, Page},
     {get, <<"/journal/:entry/:asset">>, _}] = zev_content:routes(<<"/journal/:entry">>, Options),
    ?assertMatch(#{status := 308, body := <<>>, headers := #{
        <<"location">> := <<"/journal/one/?view=full">>}},
        Page((ctx(Loaded, <<"one">>))#{request => #{method => <<"HEAD">>,
            path => <<"/journal/one">>, query_string => <<"view=full">>}})),
    ?assertMatch(#{status := 404}, Page((ctx(Loaded, <<"missing">>))#{
        request => #{method => <<"GET">>, path => <<"/journal/missing">>}})),
    ?assertMatch([{get, <<"/diary/:asset">>, _}, {get, <<"/diary/:asset/">>, _},
        {get, <<"/diary/:asset/:asset_">>, _}], zev_content:routes(<<"/diary/:asset/">>, Options)),
    ?assertError({invalid_content_route, <<"/journal">>}, zev_content:routes(<<"/journal">>, Options)).

namespace_symlink_test() ->
    with_directory(fun(Root) ->
        Outside = filename:join(Root, "outside"), ok = file:make_dir(Outside),
        Link = filename:join(Root, "posts"), ok = file:make_symlink(Outside, Link),
        ?assertError({invalid_content_directory, Link}, zev_content:load(Root,
            #{prefix => <<"posts/">>, renderer => {zev_content_fixture, #{}}}))
    end).

bound_snapshot_entries_test() -> with_directory(fun(Dir) ->
    [begin
        Path = filename:join([Dir, Bundle, Name]),
        ok = filelib:ensure_dir(Path),
        ok = file:write_file(Path, ~"fixture")
    end || {Bundle, Name} <- [{"trip", "photo.jpg"}, {"trip", "post.css"},
        {"trip", "private.js"}, {"draft", "hidden.jpg"}]],
    Sources = #{~"trip/index" => #{slug => ~"café", styles => [~"post.css"]},
        ~"ordinary" => #{}, ~"draft/index" => #{draft => true}},
    Options = #{renderer => {zev_content_fixture, #{directory => Dir, sources => Sources}},
        path => ~"/journal/:entry"},
    Old = zev_content:load(Dir, Options),
    Expected = [{asset, ~"/journal/caf%C3%A9/photo.jpg"},
        {asset, ~"/journal/caf%C3%A9/post.css"},
        {page, ~"/journal/caf%C3%A9/"}, {page, ~"/journal/ordinary/"}],
    ?assertEqual(Expected, zev_content:entries(Old)),
    ?assertEqual(maps:get(url, zev_content:metadata(~"café", Old)),
        proplists:get_value(page, Expected)),
    Root = zev_content:load(Dir, Options#{path => ~"/:entry"}),
    ?assertEqual([{asset, ~"/caf%C3%A9/photo.jpg"}, {asset, ~"/caf%C3%A9/post.css"},
        {page, ~"/caf%C3%A9/"}, {page, ~"/ordinary/"}], zev_content:entries(Root)),
    ok = file:delete(filename:join([Dir, "trip", "photo.jpg"])),
    New = zev_content:load(Dir, Options),
    ?assertEqual(Expected -- [{asset, ~"/journal/caf%C3%A9/photo.jpg"}],
        zev_content:entries(New)),
    ?assertEqual(Expected, zev_content:entries(Old)),
    ?assertEqual([], zev_content:entries(zev_content:load("unused",
        #{path => ~"/:entry", renderer => {zev_content_fixture, #{}}}))),
    ?assertError({unbound_content_collection, entries}, zev_content:entries(load(#{})))
end).

bound_snapshot_urls_and_listing_test() ->
    Sources = #{~"café+tea" => #{title => ~"Tea", date => ~"2026-10-01"},
        ~"later" => #{date => ~"2026-10-01T00:00:00.000001Z"},
        ~"draft" => #{draft => true}, ~"undated" => #{}},
    Options = #{renderer => {zev_content_fixture, Sources}, path => ~"/site/café+news/:entry"},
    Old = zev_content:load("unused", Options),
    Url = ~"/site/caf%C3%A9%2Bnews/caf%C3%A9%2Btea/",
    ?assertMatch(#{url := Url, index_url := ~"/site/caf%C3%A9%2Bnews", date := ~"2026-10-01",
        published_at := 1790812800000000},
        zev_content:metadata(~"café+tea", Old)),
    ?assertEqual(~"/site/café+news", zev_content:index_path(Old)),
    RootBound = zev_content:load("unused", Options#{path => ~"/:entry"}),
    ?assertEqual(~"/", zev_content:index_path(RootBound)),
    ?assertEqual(~"/", maps:get(index_url, zev_content:metadata(~"later", RootBound))),
    ?assertError({unbound_content_collection, index_path}, zev_content:index_path(load(#{}))),
    {ok, #{data := [#{slug := ~"later"}], meta := #{has_more := true}}} =
        zev_content:list(ctx(Old, <<>>), articles, #{limit => 1}),
    {ok, #{data := [#{url := Url}], meta := #{has_more := false}}} =
        zev_content:list(ctx(Old, <<>>), articles, #{filter => #{title => ~"Tea"}}),
    {ok, #{data := Rows}} = zev_content:list(ctx(Old, <<>>), articles, #{}),
    ?assertEqual([~"later", ~"café+tea", ~"undated"], [maps:get(slug, R) || R <- Rows]),
    [{get, ~"/site/café+news/:entry", Page} | _] = zev_content:routes(Old, #{engine => articles}),
    RequestCtx = (ctx(Old, ~"café+tea"))#{request => #{method => ~"GET", path => Url}},
    ?assertMatch(#{status := 200}, Page(RequestCtx)),
    ?assertMatch(#{status := 308, headers := #{~"location" := Url}},
        Page(RequestCtx#{request => #{path => ~"/site/caf%C3%A9%2Bnews/caf%C3%A9%2Btea"}})),
    New = zev_content:load("unused", Options#{path => ~"/renamed/:entry"}),
    ?assertEqual(Url, maps:get(url, zev_content:metadata(~"café+tea", Old))),
    ?assertEqual(~"/renamed/caf%C3%A9%2Btea/", maps:get(url, zev_content:metadata(~"café+tea", New))),
    [ ?assertError({invalid_content_route, Path}, zev_content:load("unused", Options#{path => Path})) ||
        Path <- [~"/journal", ~"/:year/:entry", ~"//journal/:entry", ~"/journal/%20/:entry",
            ~"/journal/:bad-name", ~"/journal/../:entry", ~"/journal/:entry/x", false]],
    ?assertError({invalid_option, content, limit, expected_1_to_100},
        zev_content:list(ctx(Old, <<>>), articles, #{limit => 0})).

date_normalization_test() ->
    Dates = #{~"day" => #{date => ~"2026-10-01"},
        ~"equivalent" => #{date => ~"2026-10-01T02:00:00+02:00"},
        ~"newer" => #{date => ~"2026-09-30T23:30:00-02:00"},
        ~"fraction" => #{date => ~"2026-10-01t00:00:00.000001z"}},
    Loaded = load(Dates),
    [ ?assertEqual(maps:get(date, Source), maps:get(date, zev_content:metadata(Name, Loaded))) ||
        {Name, Source} <- maps:to_list(Dates)],
    ?assertEqual(maps:get(published_at, zev_content:metadata(~"day", Loaded)),
        maps:get(published_at, zev_content:metadata(~"equivalent", Loaded))),
    {ok, #{data := Rows}} = zev_content:list(ctx(Loaded, <<>>), articles, #{}),
    ?assertEqual([~"newer", ~"fraction", ~"day", ~"equivalent"], [maps:get(slug, R) || R <- Rows]),
    {ok, #{data := Lexical}} = zev_content:list(Loaded, #{sort => [{date, asc}]}),
    ?assertEqual(~"newer", maps:get(slug, hd(Lexical))),
    ?assertMatch(#{published_at := 1709164800000000},
        zev_content:metadata(~"leap", load(#{~"leap" => #{date => ~"2024-02-29"}}))),
    [ ?assertError({invalid_content_date, ~"invalid", Value,
            expected_date_or_rfc3339_with_microsecond_precision},
        load(#{~"invalid" => #{date => Value, draft => true}})) || Value <- [
            ~"2026-02-29", ~"2026-13-01", ~"2026-1-01", ~"2026-01-01junk", <<>>, null,
            ~"2026-01-01T24:00:00Z", ~"2026-01-01T00:60:00Z", ~"2026-01-01T00:00:60Z",
            ~"2026-01-01T00:00:00", ~"2026-01-01T00:00:00+24:00", ~"2026-01-01T00:00:00+00:60",
            ~"2026-01-01T00:00:00-00:00", ~"2026-01-01T00:00:00.1234567Z"]].

bound_layouts_and_styles_test() ->
    with_directory(fun(Dir) ->
        Css = filename:join([Dir, "special", "post.css"]),
        ok = filelib:ensure_dir(Css), ok = file:write_file(Css, ~"article {color: red}"),
        ok = file:make_symlink(Css, filename:join([Dir, "special", "alias.css"])),
        ok = file:write_file(filename:join([Dir, "special", ".hidden.css"]), ~"hidden"),
        ok = file:write_file(filename:join([Dir, "special", "script.js"]), ~"private"),
        ok = file:write_file(filename:join([Dir, "special", "photo.jpg"]), ~"image"),
        Sources = #{~"special/index" => #{title => ~"Special", layout => ~"feature", styles => [~"post.css"]},
            ~"ordinary" => #{title => ~"Ordinary"}},
        Options = #{renderer => {zev_content_fixture, #{directory => Dir, sources => Sources}},
            path => ~"/journal/:entry", layout => ~"default", layouts => #{~"feature" => ~"feature-layout"}},
        Loaded = zev_content:load(Dir, Options),
        Ctx0 = ctx(Loaded, ~"special"),
        View = maps:get(view, Ctx0),
        Ctx = Ctx0#{view => View#{engine => shell, engines =>
            (maps:get(engines, View))#{shell => {zev_content_layout_fixture, #{}}}}},
        Page = zev_content:page(~"entry", #{engine => articles}),
        Body = iolist_to_binary(maps:get(body, Page(Ctx))),
        ?assertNotEqual(nomatch, binary:match(Body, ~"<layout>feature-layout")),
        ?assertNotEqual(nomatch, binary:match(Body, ~"/journal/special/</url>")),
        ?assertNotEqual(nomatch, binary:match(Body, ~B'<link rel="stylesheet" href="/journal/special/post.css">')),
        Override = zev_content:page(~"entry", #{engine => articles, layout => ~"override", styles => []}),
        OverrideBody = iolist_to_binary(maps:get(body, Override(Ctx))),
        ?assertNotEqual(nomatch, binary:match(OverrideBody, ~"<layout>override")),
        ?assertEqual(nomatch, binary:match(OverrideBody, ~"stylesheet")),
        OrdinaryCtx = Ctx#{params => #{~"entry" => ~"ordinary"}, request => #{path => ~"/journal/ordinary/"}},
        ?assertNotEqual(nomatch, binary:match(iolist_to_binary(maps:get(body, Page(OrdinaryCtx))), ~"<layout>default")),
        Asset = zev_content:asset(~"entry", ~"asset", #{engine => articles}),
        AssetCtx = Ctx#{params => #{~"entry" => ~"special", ~"asset" => ~"post.css"}},
        ?assertMatch(#{status := 200, body := ~"article {color: red}", headers := #{
            ~"content-type" := ~"text/css; charset=utf-8", ~"x-content-type-options" := ~"nosniff"}}, Asset(AssetCtx)),
        [ ?assertMatch(#{status := 404}, Asset(Ctx#{params => #{~"entry" => ~"special", ~"asset" => Private}})) ||
            Private <- [~"alias.css", ~".hidden.css", ~"script.js", ~"index.md"]],
        ?assertError({content_asset_size_limit, ~"special/post.css", 5},
            zev_content:load(Dir, Options#{max_asset_bytes => 5})),
        ok = file:write_file(Css, ~"updated"),
        New = zev_content:load(Dir, Options),
        ?assertMatch(#{body := ~"article {color: red}"}, Asset(AssetCtx)),
        ?assertMatch(#{body := ~"updated"}, Asset((ctx(New, ~"special"))#{params => maps:get(params, AssetCtx)})),
        DraftSources = Sources#{~"special/index" => (maps:get(~"special/index", Sources))#{draft => true}},
        Draft = zev_content:load(Dir, Options#{renderer => {zev_content_fixture, DraftSources}}),
        ?assertMatch(#{status := 404}, Asset((ctx(Draft, ~"special"))#{params => maps:get(params, AssetCtx)})),
        [ ?assertError({invalid_content_style, ~"special/index", Style, expected_existing_adjacent_css},
            zev_content:load(Dir, Options#{renderer => {zev_content_fixture,
                #{~"special/index" => #{styles => [Style], draft => true}}}})) ||
            Style <- [~"missing.css", ~"alias.css", ~".hidden.css", ~"../post.css", ~"/post.css",
                ~"photo.jpg", ~"https://example.org/post.css"]],
        ?assertError({unknown_content_layout, ~"special/index", ~"missing"},
            zev_content:load(Dir, Options#{renderer => {zev_content_fixture,
                #{~"special/index" => #{layout => ~"missing", draft => true}}}})),
        ok = file:delete(Css),
        ?assertError({invalid_content_style, ~"special/index", ~"post.css", expected_existing_adjacent_css},
            zev_content:load(Dir, Options)),
        ?assertMatch(#{body := ~"article {color: red}"}, Asset(AssetCtx))
    end).

legacy_presentation_metadata_test() ->
    Loaded = load(#{~"ordinary" => #{layout => ~"uninterpreted", styles => [~"https://example.org/site.css"]}}),
    ?assertMatch(#{layout := ~"uninterpreted", styles := [~"https://example.org/site.css"]},
        zev_content:metadata(~"ordinary", Loaded)),
    ?assertEqual(false, maps:is_key(url, zev_content:metadata(~"ordinary", Loaded))).

with_directory(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-bundle-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    try Fun(Dir) after file:del_dir_r(Dir) end.

listing_sort_order_test() ->
    Loaded = load(#{
        ~"missing" => #{},
        ~"null" => #{title => null},
        ~"b" => #{title => ~"B", tags => [~"x"]},
        ~"a2" => #{title => ~"A", tags => []},
        ~"a1" => #{title => ~"A"}}),
    Slugs = fun(Query) ->
        {ok, #{data := Rows}} = zev_content:list(Loaded, Query),
        [Slug || #{slug := Slug} <- Rows]
    end,
    ?assertEqual([~"a1", ~"a2", ~"b", ~"missing", ~"null"], Slugs(#{sort => []})),
    ?assertEqual([~"a2", ~"a1", ~"b", ~"null", ~"missing"],
        Slugs(#{sort => [{title, asc}, {tags, desc}]})),
    ?assertEqual([~"a1", ~"a2", ~"b", ~"null", ~"missing"], Slugs(#{sort => [{title, asc}]})),
    ?assertEqual([~"b", ~"a1", ~"a2", ~"null", ~"missing"], Slugs(#{sort => [{title, desc}]})),
    ?assertEqual([~"a2", ~"b", ~"a1", ~"missing", ~"null"], Slugs(#{sort => [{tags, asc}]})),
    ?assertEqual([~"null"], Slugs(#{filter => #{title => null}})),
    ?assertEqual([~"a2"], Slugs(#{filter => #{title => ~"A", tags => []}})).

renderer_contract_test() ->
    ?assertError({invalid_option, content, renderer, module_unavailable},
        zev_content:load("unused", #{renderer => {missing_content_renderer, #{}}})),
    ?assertError({invalid_option, content, renderer, expected_binary_templates}, load(#{foo => #{}})),
    ?assertError({invalid_content_metadata, ~"a", title}, load(#{~"a" => #{title => 42}})),
    ?assertError({invalid_content_metadata, ~"a", tags}, load(#{~"a" => #{tags => [42]}})),
    ?assertError({invalid_content_slug, ~"a", _}, load(#{~"a" => #{slug => <<"a", 160/utf8, "b">>}})),
    ?assertError({invalid_option, content, prefix, _},
        zev_content:load("unused", #{prefix => ~"posts/\n", renderer => {zev_content_fixture, #{}}})),
    Loaded = load(#{~"a" => #{url => ~"javascript:x", tags => [~"a", ~"b"]}, ~"b" => #{}}),
    {ok, #{data := [Row]}} = zev_content:list(Loaded, #{tag => ~"b"}),
    ?assertNot(maps:is_key(url, Row)),
    ?assertNot(maps:is_key(url, maps:get(metadata, Row))).
