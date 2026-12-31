-module(zev_dev_tests).
-include_lib("eunit/include/eunit.hrl").

snapshot_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-watch-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Root, "src/example.erl")),
    ok = filelib:ensure_dir(filename:join(Root, "priv/views/index.mustache")),
    try
        Source = filename:join(Root, "src/example.erl"),
        Template = filename:join(Root, "priv/views/index.mustache"),
        ok = file:write_file(Source, <<"one">>),
        ok = file:write_file(Template, <<"hello">>),
        First = zev_dev:snapshot(Root, Root),
        ?assertEqual(First, zev_dev:snapshot(unicode:characters_to_binary(Root),
            unicode:characters_to_binary(Root))),
        %% Same-size writes in the same second must still be detected.
        ok = file:write_file(Source, <<"two">>),
        Second = zev_dev:snapshot(Root, Root),
        ?assertNotEqual(First, Second),
        ?assertMatch({source, _}, maps:get(Source, Second)),
        ?assertMatch({resource, _}, maps:get(Template, Second)),
        ?assertMatch({settings, missing}, maps:get(filename:join(Root, "rebar.config"), Second)),
        ok = file:write_file(filename:join(Root, "src/.editor-save"), <<"hidden">>),
        ok = file:make_symlink(Template, filename:join(Root, "priv/alias")),
        ok = filelib:ensure_dir(filename:join(Root, "_build/ignored.beam")),
        ok = file:write_file(filename:join(Root, "_build/ignored.beam"), <<"ignored">>),
        ?assertEqual(Second, zev_dev:snapshot(Root, Root)),
        ok = file:delete(Template),
        ?assertNot(maps:is_key(Template, zev_dev:snapshot(Root, Root)))
    after file:del_dir_r(Root)
    end.

resource_paths_preserve_state_test_() ->
    [{timeout, 10, fun() -> resource_paths_preserve_state(Format, Layout) end} ||
        {Format, Layout} <- [{list, flat}, {binary, flat}, {binary, nested}]].

resource_paths_preserve_state(Format, Layout) ->
    resource_paths_preserve_state(Format, Layout, none).

%% The optional adapter must watch exactly its manifest, including a configured
%% file outside priv. Other priv resources still need an application restart.
manifest_paths_preserve_state_test_() ->
    case code:ensure_loaded(zev_asset_manifest) of
        {module, zev_asset_manifest} ->
            [{timeout, 15, fun() -> resource_paths_preserve_state(binary, flat, Location) end}
                || Location <- [priv, external]];
        _ -> []
    end.

resource_paths_preserve_state(Format, Layout, ManifestLocation) ->
    Temp = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-watch-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Root = filename:join(Temp, case Layout of
        flat -> "zev_dev_fixture";
        nested -> "docs/zev_dev_fixture"
    end),
    {BuildRoot, Options} = case Layout of
        flat -> {Root, #{browser_reload => false}};
        nested -> {Temp, #{browser_reload => false, source_dir => unicode:characters_to_binary(Root)}}
    end,
    Ebin = filename:join(Root, "ebin"),
    Css = filename:join([Root, "priv", "static", "site.css"]),
    Template = filename:join([Root, "priv", "views", "home.mustache"]),
    Input = filename:join([Root, "assets", "card.css"]),
    Public = filename:join([Root, "priv", "public", ".well-known", "security.txt"]),
    [ok = filelib:ensure_dir(P) || P <- [filename:join(Ebin, "unused"),
        filename:join(Root, "src/unused"), Css, Template, Input, Public]],
    ok = file:write_file(Css, <<"before">>),
    ok = file:write_file(Template, <<"before">>),
    ok = file:write_file(Input, <<"before">>),
    ok = file:write_file(Public, <<"before">>),
    Manifest = manifest_fixture(ManifestLocation, Root, Temp),
    true = code:add_patha(Ebin),
    ok = application:load({application, zev_dev_fixture, [{vsn, "test"},
        {modules, [zev_dev_fixture]}, {applications, [kernel, stdlib, zev]},
        {mod, {zev_application, zev_dev_fixture}}]}),
    application:set_env(zev_dev, fixture_directory, {Root, Format}),
    try
        {ok, _} = application:ensure_all_started(zev_dev_fixture),
        {ok, Watcher} = zev_dev:start(zev_dev_fixture, unicode:characters_to_binary(BuildRoot), Options),
        ?assertMatch(#{source := Root}, gen_server:call(Watcher, status)),
        Worker = whereis(zev_dev_fixture), State = gen_server:call(Worker, state),
        check_manifest_watching(Manifest, Watcher, Worker),
        Owner = zev_resources:whereis_name(zev_dev_fixture),
        {Version, _} = persistent_term:get({zev_resources, zev_dev_fixture}),
        %% Saving private inputs for a manual processor leaves the running app
        %% and its resource version intact until public output is published.
        ok = file:write_file(Input, <<"@import missing;">>),
        Watcher ! poll, _ = gen_server:call(Watcher, status),
        Watcher ! poll, _ = gen_server:call(Watcher, status),
        ?assertEqual(Version, zev_resources:version(zev_dev_fixture)),
        ?assertEqual(Worker, whereis(zev_dev_fixture)),
        ?assertEqual(State, gen_server:call(Worker, state)),
        ok = file:write_file(Css, <<"after">>),
        ok = file:write_file(Template, <<"after">>),
        await_version(Version, 100),
        ?assertEqual(Worker, whereis(zev_dev_fixture)),
        ?assertEqual(State, gen_server:call(Worker, state)),
        ?assertEqual(Owner, zev_resources:whereis_name(zev_dev_fixture)),
        {_, Handler} = persistent_term:get({zev_resources, zev_dev_fixture}),
        ?assertMatch(#{status := 200, body := <<"after">>},
            zev_web:handle(Handler, zev_web:request(get, <<"/static/site.css">>))),
        ?assertMatch(#{result := ready}, gen_server:call(Watcher, status)),
        {Refreshed, _} = persistent_term:get({zev_resources, zev_dev_fixture}),
        ok = file:write_file(Template, <<"{{> missing_partial}}">>),
        await_result(Watcher, resource_error, 100),
        ?assertMatch({Refreshed, _}, persistent_term:get({zev_resources, zev_dev_fixture})),
        ?assertEqual(Worker, whereis(zev_dev_fixture)),
        ?assertEqual(State, gen_server:call(Worker, state)),
        ok = file:write_file(Template, <<"recovered">>),
        await_version(Refreshed, 100),
        ?assertMatch(#{result := ready}, gen_server:call(Watcher, status)),
        ?assertEqual(Worker, whereis(zev_dev_fixture)),
        {Recovered, _} = persistent_term:get({zev_resources, zev_dev_fixture}),
        ok = file:write_file(Public, <<"after">>),
        await_version(Recovered, 100),
        ?assertEqual(Worker, whereis(zev_dev_fixture)),
        ?assertEqual(State, gen_server:call(Worker, state)),
        {PublicVersion, PublicHandler} = persistent_term:get({zev_resources, zev_dev_fixture}),
        ?assertMatch(#{status := 200, body := <<"after">>},
            zev_web:handle(PublicHandler, zev_web:request(get, ~"/.well-known/security.txt"))),
        ok = file:delete(Public),
        await_version(PublicVersion, 100),
        ?assertEqual(Worker, whereis(zev_dev_fixture)),
        {Deleted, DeletedHandler} = persistent_term:get({zev_resources, zev_dev_fixture}),
        ?assertMatch(#{status := 404},
            zev_web:handle(DeletedHandler, zev_web:request(get, ~"/.well-known/security.txt"))),
        %% Resources outside the configured view/static folders require restart.
        ok = file:write_file(filename:join(Root, "priv/settings.txt"), <<"changed">>),
        await_version(Deleted, 100),
        ?assertMatch(#{result := ready}, gen_server:call(Watcher, status)),
        ?assertNotEqual(Worker, whereis(zev_dev_fixture)),
        ?assertNotEqual(State, gen_server:call(zev_dev_fixture, state))
    after
        zev_dev:stop(zev_dev_fixture),
        application:stop(zev_dev_fixture), application:unload(zev_dev_fixture),
        application:unset_env(zev_dev, fixture_directory),
        application:unset_env(zev_dev, fixture_manifest),
        code:del_path(Ebin), file:del_dir_r(Temp)
    end.

manifest_fixture(none, _, _) -> none;
manifest_fixture(Location, Root, Temp) ->
    Directory = case Location of
        priv -> filename:join(Root, "priv");
        external -> filename:join(Temp, "external")
    end,
    File = filename:join(Directory, "asset-manifest.json"),
    Manifest = zev_asset_manifest:create(#{}, #{}),
    Build = filename:join([Root, "priv/static", zev_asset_manifest:build(Manifest)]),
    ok = filelib:ensure_dir(filename:join(Build, "unused")),
    ok = filelib:ensure_dir(File),
    Bytes = zev_asset_manifest:encode(Manifest),
    ok = file:write_file(File, Bytes),
    ok = file:write_file(filename:join(Directory, "unrelated.txt"), ~"unrelated"),
    application:set_env(zev_dev, fixture_manifest, #{file => unicode:characters_to_binary(File)}),
    {Location, File, Bytes}.

check_manifest_watching(none, _, _) -> ok;
check_manifest_watching({Location, File, Bytes}, Watcher, Worker) ->
    #{seen := Snapshot} = sys:get_state(Watcher),
    ?assert(maps:is_key(File, Snapshot)),
    case Location of
        external -> ?assertNot(maps:is_key(filename:join(filename:dirname(File), "unrelated.txt"), Snapshot));
        priv -> ok
    end,
    Version = zev_resources:version(zev_dev_fixture),
    ok = file:delete(File),
    await_result(Watcher, resource_error, 100),
    ?assertEqual(Version, zev_resources:version(zev_dev_fixture)),
    ?assertEqual(Worker, whereis(zev_dev_fixture)),
    ok = file:write_file(File, [Bytes, "\n"]),
    await_version(Version, 100),
    ?assertEqual(Worker, whereis(zev_dev_fixture)).

%% This package remains independently usable without the optional build library.
%% The umbrella suite exercises both libraries together; generated-app integration
%% additionally runs the real pinned compiler.
tailwind_snapshot_publication_test_() ->
    case code:ensure_loaded(zev_tailwind) of
        {module, zev_tailwind} -> {timeout, 20, fun tailwind_snapshot_publication/0};
        _ -> []
    end.

tailwind_snapshot_publication() ->
    Temp = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev tailwind watcher " ++ integer_to_list(erlang:unique_integer([positive]))),
    Root = filename:join(Temp, "zev_dev_fixture"),
    Ebin = filename:join(Root, "ebin"),
    Template = filename:join(Root, "priv/views/home.mustache"),
    Input = filename:join(Root, "assets/tailwind.css"),
    Output = filename:join(Root, "priv/static/built/tailwind.css"),
    Exe = filename:join([Root, "_build", "tailwind", "4.3.3", zev_tailwind:platform()]),
    Started = filename:join(Root, "_build/tailwind/started"),
    Continue = filename:join(Root, "_build/tailwind/continue"),
    Script = <<"#!/bin/sh\nvalue=$(cat \"$2\")\n"
        "case \"$value\" in fail) exit 7;; slow) touch _build/tailwind/started; "
        "while [ ! -f _build/tailwind/continue ]; do :; done;; esac\n"
        "printf '%s' \"$value\" > \"$4\"\n">>,
    [ok = filelib:ensure_dir(P) || P <- [filename:join(Ebin, "unused"),
        filename:join(Root, "src/unused"), Input, Template, Exe]],
    ok = file:write_file(Input, <<"before">>),
    ok = file:write_file(Template, <<"before">>),
    ok = file:write_file(Exe, Script), ok = file:change_mode(Exe, 8#755),
    Config = #{version => "4.3.3", input => "assets/tailwind.css",
        output => "priv/static/built/tailwind.css", checksums =>
            #{zev_tailwind:platform() => binary:encode_hex(crypto:hash(sha256, Script), lowercase)}},
    ok = file:write_file(filename:join(Root, "tailwind.config"), io_lib:format("~tp.~n", [Config])),
    ok = zev_tailwind:build(Root),
    true = code:add_patha(Ebin),
    ok = application:load({application, zev_dev_fixture, [{vsn, "test"},
        {modules, [zev_dev_fixture]}, {applications, [kernel, stdlib, zev]},
        {mod, {zev_application, zev_dev_fixture}}]}),
    application:set_env(zev_dev, fixture_directory, {Root, list}),
    try
        {ok, _} = application:ensure_all_started(zev_dev_fixture),
        {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
        Worker = whereis(zev_dev_fixture),
        {Version, _} = persistent_term:get({zev_resources, zev_dev_fixture}),
        Initial = zev_dev:snapshot(Root, Root),
        ?assertNot(maps:is_key(Output, Initial)),
        ok = file:write_file(Input, <<"fail">>),
        ok = file:write_file(Template, <<"must not publish">>),
        await_result(Watcher, compile_error, 100),
        ?assertMatch({Version, _}, persistent_term:get({zev_resources, zev_dev_fixture})),
        ?assertEqual({ok, <<"before">>}, file:read_file(Output)),
        %% Pause a compiler, edit again while it runs, and release it. The stale
        %% build must never publish; only the newer snapshot may advance resources.
        ok = file:write_file(Input, <<"slow">>),
        await_file(Started, 100),
        ok = file:write_file(Input, <<"after">>),
        ok = file:write_file(Template, <<"after">>),
        ok = file:write_file(Continue, <<>>),
        await_version(Version, 200),
        ?assertEqual({ok, <<"after">>}, file:read_file(Output)),
        ?assertEqual(Worker, whereis(zev_dev_fixture)),
        {Stable, Handler} = persistent_term:get({zev_resources, zev_dev_fixture}),
        ?assertMatch(#{status := 200, body := <<"after">>},
            zev_web:handle(Handler, zev_web:request(get, <<"/static/built/tailwind.css">>))),
        %% Output changes alone cannot cause a second compilation/reload loop.
        ok = file:write_file(Output, <<"external output">>),
        timer:sleep(1100),
        ?assertMatch({Stable, _}, persistent_term:get({zev_resources, zev_dev_fixture})),
        %% Stop with a compiler still running: no child or private output remains.
        ok = file:delete(Started), ok = file:delete(Continue),
        ok = file:write_file(Input, <<"slow">>),
        await_file(Started, 100),
        #{build := #{port := Port}} = sys:get_state(Watcher),
        ok = zev_dev:stop(zev_dev_fixture),
        ?assertEqual(undefined, erlang:port_info(Port)),
        ?assertEqual([], filelib:wildcard(filename:join(Root, "_build/tailwind/css-*.css")))
    after
        zev_dev:stop(zev_dev_fixture),
        application:stop(zev_dev_fixture), application:unload(zev_dev_fixture),
        application:unset_env(zev_dev, fixture_directory),
        code:del_path(Ebin), file:del_dir_r(Temp)
    end.
await_file(_, 0) -> error(compiler_start_timeout);
await_file(Path, Tries) ->
    case filelib:is_regular(Path) of
        true -> ok;
        false -> timer:sleep(25), await_file(Path, Tries - 1)
    end.

await_version(_, 0) -> error(resource_refresh_timeout);
await_version(Version, Tries) ->
    case persistent_term:get({zev_resources, zev_dev_fixture}, undefined) of
        {New, _} when New =/= Version -> ok;
        _ -> timer:sleep(25), await_version(Version, Tries - 1)
    end.

await_result(_, _, 0) -> error(watcher_result_timeout);
await_result(Watcher, Result, Tries) ->
    case gen_server:call(Watcher, status) of
        #{result := Result} -> ok;
        _ -> timer:sleep(25), await_result(Watcher, Result, Tries - 1)
    end.
