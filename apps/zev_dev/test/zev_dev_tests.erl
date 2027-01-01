-module(zev_dev_tests).
-include_lib("eunit/include/eunit.hrl").
-export([log/2]).

snapshot_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-watch-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Root, "src/example.erl")),
    ok = filelib:ensure_dir(filename:join(Root, "priv/views/index.mustache")),
    try
        Source = filename:join(Root, "src/example.erl"),
        Template = filename:join(Root, "priv/views/index.mustache"),
        ok = file:write_file(Source, <<"one">>),
        ok = file:write_file(Template, <<"hello">>),
        Assets = [filename:join(Root, "priv/views/" ++ Name)
                  || Name <- ["rebar.lock", "tailwind.config", "demo.app.src", "sample.erl"]],
        App = filename:join(Root, "src/example.app.src"),
        [ok = file:write_file(File, ~"example") || File <- [App | Assets]],
        First = zev_dev:snapshot(Root, Root),
        ?assertMatch({settings, _}, maps:get(App, First)),
        [?assertMatch({resource, _}, maps:get(Asset, First)) || Asset <- Assets],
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

%% Build settings are the files the build reads, where it reads them. A file with
%% one of their names elsewhere in the watched folders is an ordinary file.
settings_locations_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-watch-" ++ integer_to_list(erlang:unique_integer([positive]))),
    App = filename:join(Root, "apps/example"),
    Settings = [filename:join(Root, "rebar.config"), filename:join(Root, "rebar.lock"),
        filename:join(App, "rebar.config"), filename:join(App, "src/example.app.src")],
    Ordinary = [filename:join(App, Name) || Name <- ["priv/public/rebar.lock", "priv/rebar.config",
        "priv/views/tailwind.config", "priv/templates/example.app.src", "src/nested/example.app.src",
        "include/rebar.config.script"]],
    try
        [begin ok = filelib:ensure_dir(Path), ok = file:write_file(Path, ~"#{}.\n") end || Path <- Settings ++ Ordinary],
        Snapshot = zev_dev:snapshot(Root, App),
        [?assertMatch({Path, {settings, _}}, {Path, maps:get(Path, Snapshot)}) || Path <- Settings],
        [?assertMatch({Path, {resource, _}}, {Path, maps:get(Path, Snapshot)}) || Path <- Ordinary],
        %% Watched where they would be, so that adding one is noticed.
        [?assertMatch({Path, {settings, missing}}, {Path, maps:get(Path, Snapshot)}) || Path <-
            [filename:join(Root, "rebar.config.script"), filename:join(App, "tailwind.config")]],
        %% Only the project root has a lock file.
        ?assertNot(maps:is_key(filename:join(App, "rebar.lock"), Snapshot))
    after file:del_dir_r(Root)
    end.

%% A public file that happens to be called `rebar.lock` is published like any
%% other; a change to the project's own `rebar.config` still asks for a restart.
settings_named_file_elsewhere_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun settings_named_file_elsewhere/2) end}.

settings_named_file_elsewhere(Root, _) ->
    {ok, _} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
    Worker = whereis(zev_dev_fixture),
    Version = zev_resources:version(zev_dev_fixture),
    ok = file:write_file(filename:join(Root, "priv/public/rebar.lock"), ~"public"),
    await_version(Version, 800),
    ?assertMatch(#{result := ready}, zev_dev:status(zev_dev_fixture)),
    ?assertEqual(Worker, whereis(zev_dev_fixture)),
    ok = file:write_file(filename:join(Root, "rebar.config"), ~"{deps, []}.\n"),
    await_status(restart_required, 800).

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
%% A watched path can be impossible to read for a moment: an editor swapping a
%% file in, a half-saved tailwind.config. The tests below make the snapshot fail
%% at each place the watcher takes one. The watcher must stay up, keep the
%% running app as it was, and apply the change once the files read again.
%%
%% They do not use `chmod 000`: root reads such a file anyway. A regular file
%% where the `priv` directory belongs fails for every user, because the
%% application's resource directories below it can no longer be inspected.
unreadable_file_when_compile_finishes_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun unreadable_file_when_compile_finishes/2) end}.

unreadable_file_when_compile_finishes(Root, Temp) ->
    Source = filename:join(Root, "src/zev_dev_probe.erl"),
    Staged = filename:join(Temp, "staged/zev_dev_probe.erl"),
    Rebar = filename:join(Temp, "bin/rebar3"),
    Broken = filename:join(Temp, "broken"),
    Probe = fun(Version) -> io_lib:format(
        "-module(zev_dev_probe).~n-export([version/0]).~nversion() -> ~p.~n", [Version]) end,
    [ok = filelib:ensure_dir(P) || P <- [Staged, Rebar]],
    ok = file:write_file(Source, Probe(1)),
    {ok, zev_dev_probe} = compile:file(Source, [{outdir, filename:join(Root, "ebin")}]),
    ok = file:write_file(Staged, Probe(2)),
    {ok, zev_dev_probe} = compile:file(Staged, [{outdir, filename:dirname(Staged)}]),
    %% Stands in for `rebar3 do clean --apps APP, compile`, which the watcher runs
    %% in the project root. Every build succeeds. The first one also ends with a
    %% watched path that cannot be read.
    ok = file:write_file(Rebar, ~"""
        #!/bin/sh
        cp ../staged/zev_dev_probe.beam ebin/zev_dev_probe.beam || exit 1
        if [ ! -e ../broken ]; then
            mv priv ../priv && : > priv && : > ../broken || exit 1
        fi
        """),
    ok = file:change_mode(Rebar, 8#755),
    Path = os:getenv("PATH"),
    true = os:putenv("PATH", filename:dirname(Rebar) ++ ":" ++ Path),
    try
        {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
        ?assertEqual(1, zev_dev_probe:version()),
        ok = file:write_file(Source, Probe(2)),
        await_file(Broken, 800),
        await_status(compile_error, 800),
        ?assertEqual(Watcher, watcher()),
        %% The new build is on disk, but nothing was applied while unverified.
        ?assertEqual(1, zev_dev_probe:version()),
        %% Readable again, with exactly the contents the build was started from.
        ok = file:delete(filename:join(Root, "priv")),
        ok = file:rename(filename:join(Temp, "priv"), filename:join(Root, "priv")),
        await(fun() -> zev_dev_probe:version() =:= 2 end, 800),
        await_status(ready, 800),
        ?assertEqual(Watcher, watcher())
    after
        os:putenv("PATH", Path),
        code:purge(zev_dev_probe), code:delete(zev_dev_probe), code:purge(zev_dev_probe)
    end.

invalid_tailwind_config_when_tailwind_finishes_test_() ->
    case code:ensure_loaded(zev_tailwind) of
        {module, zev_tailwind} ->
            {timeout, 60, fun() -> watched_fixture(fun invalid_tailwind_config_when_tailwind_finishes/2) end};
        _ -> []
    end.

invalid_tailwind_config_when_tailwind_finishes(Root, _) ->
    Input = filename:join(Root, "assets/tailwind.css"),
    Output = filename:join(Root, "priv/static/built/tailwind.css"),
    ConfigFile = filename:join(Root, "tailwind.config"),
    Exe = filename:join([Root, "_build", "tailwind", "4.3.3", zev_tailwind:platform()]),
    Started = filename:join(Root, "_build/tailwind/started"),
    Continue = filename:join(Root, "_build/tailwind/continue"),
    %% Stands in for the compiler: `--input FILE --output FILE --minify`. It copies
    %% the input, and holds a "paused" build open until the test lets it finish.
    Script = ~"""
        #!/bin/sh
        value=$(cat "$2")
        if [ "$value" = paused ]; then
            touch _build/tailwind/started
            while [ ! -f _build/tailwind/continue ]; do sleep 0.1; done
        fi
        printf '%s' "$value" > "$4"
        """,
    [ok = filelib:ensure_dir(P) || P <- [Input, Exe]],
    ok = file:write_file(Input, ~"before"),
    ok = file:write_file(Exe, Script), ok = file:change_mode(Exe, 8#755),
    Config = io_lib:format("~tp.~n", [#{version => "4.3.3", input => "assets/tailwind.css",
        output => "priv/static/built/tailwind.css", checksums =>
            #{zev_tailwind:platform() => binary:encode_hex(crypto:hash(sha256, Script), lowercase)}}]),
    ok = file:write_file(ConfigFile, Config),
    ok = zev_tailwind:build(Root),
    {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
    Version = zev_resources:version(zev_dev_fixture),
    ok = file:write_file(Input, ~"paused"),
    await_file(Started, 800),
    %% A half-written save lands while the compiler runs, which then succeeds.
    ok = file:write_file(ConfigFile, ~"#{version => "),
    ok = file:write_file(Continue, <<>>),
    await_status(compile_error, 800),
    ?assertEqual(Watcher, watcher()),
    ?assertEqual({ok, ~"before"}, file:read_file(Output)),
    ?assertEqual(Version, zev_resources:version(zev_dev_fixture)),
    ?assertEqual([], filelib:wildcard(filename:join(Root, "_build/tailwind/css-*.css"))),
    %% The developer finishes the save; the build is repeated and published.
    ok = file:write_file(ConfigFile, Config),
    await_version(Version, 800),
    await_status(ready, 800),
    ?assertEqual({ok, ~"paused"}, file:read_file(Output)),
    ?assertEqual(Watcher, watcher()).

%% Nothing can be compared until a first snapshot succeeds, so a watcher that
%% starts (or is restarted) at a bad moment waits for one instead of failing.
unreadable_file_at_start_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun unreadable_file_at_start/2) end}.

unreadable_file_at_start(Root, Temp) ->
    Priv = filename:join(Root, "priv"),
    Template = filename:join(Root, "priv/views/home.mustache"),
    ok = file:write_file(Template, ~"before"),
    ok = file:rename(Priv, filename:join(Temp, "priv")),
    ok = file:write_file(Priv, <<>>),
    {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
    ?assertMatch(#{result := ready}, zev_dev:status(zev_dev_fixture)),
    ok = file:delete(Priv),
    ok = file:rename(filename:join(Temp, "priv"), Priv),
    await(fun() -> is_map(maps:get(seen, sys:get_state(Watcher))) end, 800),
    Version = zev_resources:version(zev_dev_fixture),
    ok = file:write_file(Template, ~"after"),
    await_version(Version, 800),
    ?assertMatch(#{result := ready}, zev_dev:status(zev_dev_fixture)),
    ?assertEqual(Watcher, watcher()).

%% OTP's default restart intensity stops the supervisor, and with it every
%% watcher, at the second failure within five seconds.
watcher_restarts_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun watcher_restarts/2) end}.

watcher_restarts(Root, _) ->
    {ok, First} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
    Supervisor = whereis(zev_dev_sup),
    Restart = fun(Pid) ->
        exit(Pid, kill),
        await(fun() -> is_pid(watcher()) andalso watcher() =/= Pid end, 800),
        watcher()
    end,
    Third = Restart(Restart(First)),
    ?assertEqual(Supervisor, whereis(zev_dev_sup)),
    ?assert(is_process_alive(Third)),
    ?assertMatch(#{result := ready}, zev_dev:status(zev_dev_fixture)).

%% rebar3 can block for good, in a hook for instance. The build then has a
%% deadline, as a Tailwind build has: the program is stopped, the build counts as
%% failed, and the next save compiles again.
compile_deadline_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun compile_deadline/2) end}.

compile_deadline(Root, Temp) ->
    Source = filename:join(Root, "src/zev_dev_probe.erl"),
    Rebar = filename:join(Temp, "bin/rebar3"),
    Block = filename:join(Temp, "block"),
    Runs = filename:join(Temp, "runs"),
    ok = filelib:ensure_dir(Rebar),
    %% Stands in for `rebar3 do clean --apps APP, compile`, run in the project
    %% root. It blocks while `../block` exists and succeeds otherwise.
    ok = file:write_file(Rebar, ~"""
        #!/bin/sh
        if [ -e ../block ]; then
            echo $$ > ../block
            echo blocked >> ../runs
            exec sleep 300
        fi
        echo finished >> ../runs
        """),
    ok = file:change_mode(Rebar, 8#755),
    Path = os:getenv("PATH"),
    true = os:putenv("PATH", filename:dirname(Rebar) ++ ":" ++ Path),
    Blocked = fun() ->
        ok = file:write_file(Block, <<>>),
        ok = file:write_file(Source, integer_to_binary(erlang:unique_integer())),
        await(fun() -> file:read_file(Block) =/= {ok, <<>>} end, 800),
        {ok, OsPid} = file:read_file(Block),
        ok = file:delete(Block),
        string:trim(binary_to_list(OsPid))
    end,
    Running = fun(OsPid) -> os:cmd("kill -0 " ++ OsPid ++ " 2>/dev/null && echo running") =/= [] end,
    try
        {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
        First = Blocked(),
        ?assertMatch(#{result := compiling}, zev_dev:status(zev_dev_fixture)),
        #{build := #{port := Port, deadline := Deadline}} = sys:get_state(Watcher),
        Left = erlang:read_timer(Deadline),
        ?assert(is_integer(Left) andalso Left =< 180000),
        %% Do not wait three minutes: deliver what the timer is going to send.
        Watcher ! {build_timeout, Port},
        await_status(compile_error, 800),
        ?assertEqual(undefined, erlang:port_info(Port)),
        await(fun() -> not Running(First) end, 800),
        ?assertEqual(Watcher, watcher()),
        %% The next save is compiled, by a build that now finishes.
        ok = file:write_file(Source, ~"next"),
        await_status(ready, 800),
        ?assertEqual({ok, ~"blocked\nfinished\n"}, file:read_file(Runs)),
        %% Stopping the watcher stops a build that is still running.
        Second = Blocked(),
        ?assert(Running(Second)),
        ok = zev_dev:stop(zev_dev_fixture),
        await(fun() -> not Running(Second) end, 800)
    after
        os:putenv("PATH", Path)
    end.

%% The watcher applies a build itself, so it cannot answer while the application
%% is slow to stop or start. The caller gets an answer either way, not an exit.
status_of_busy_watcher_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun status_of_busy_watcher/2) end}.

status_of_busy_watcher(Root, _) ->
    {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
    %% A suspended watcher answers no more than one that is restarting the app.
    ok = sys:suspend(Watcher),
    ?assertEqual({error, timeout}, zev_dev:status(zev_dev_fixture)),
    ok = sys:resume(Watcher),
    ?assertMatch(#{result := ready}, zev_dev:status(zev_dev_fixture)),
    %% A watcher that goes away while it is being asked is no longer there.
    ok = sys:suspend(Watcher),
    Self = self(),
    spawn_link(fun() -> Self ! {status, zev_dev:status(zev_dev_fixture)} end),
    await(fun() ->
        {messages, Messages} = process_info(Watcher, messages),
        lists:any(fun(Message) -> element(1, Message) =:= '$gen_call' end, Messages)
    end, 800),
    exit(Watcher, kill),
    receive {status, Status} -> ?assertEqual({error, not_found}, Status)
    after 10000 -> error(no_answer)
    end.

%% A file that stays unreadable fails every poll, twice a second, in the same
%% way. That is said once, and again only when the problem changes or returns.
lasting_problem_is_reported_once_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun lasting_problem_is_reported_once/2) end}.

lasting_problem_is_reported_once(Root, Temp) ->
    Priv = filename:join(Root, "priv"),
    Kept = filename:join(Temp, "priv"),
    {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
    %% No poll may see the folder half way through either change.
    Paused = fun(Change) -> ok = sys:suspend(Watcher), Change(), ok = sys:resume(Watcher) end,
    Break = fun() -> Paused(fun() -> ok = file:rename(Priv, Kept), ok = file:write_file(Priv, <<>>) end) end,
    Restore = fun() -> Paused(fun() -> ok = file:delete(Priv), ok = file:rename(Kept, Priv) end) end,
    %% Each call is one poll, finished; the watcher's own timer adds more.
    Polls = fun(Count) ->
        [begin Watcher ! poll, sys:get_state(Watcher) end || _ <- lists:seq(1, Count)],
        notices([])
    end,
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => self()}),
    try
        Break(),
        ?assertMatch(["Ze'ev dev: could not inspect files" ++ _], Polls(6)),
        ?assertMatch(#{result := ready}, zev_dev:status(zev_dev_fixture)),
        Restore(),
        ?assertMatch(["Ze'ev dev: files can be inspected again" ++ _], Polls(3)),
        Break(),
        ?assertMatch(["Ze'ev dev: could not inspect files" ++ _], Polls(3)),
        Restore(),
        ?assertEqual(Watcher, watcher())
    after logger:remove_handler(?MODULE)
    end.

%% A logger handler: passes the watcher's notices to the test process.
log(#{msg := {"Ze'ev dev: " ++ _ = Format, _}}, #{config := Test}) -> Test ! {notice, Format};
log(_, _) -> ok.

notices(Seen) ->
    receive {notice, Format} -> notices([Format | Seen])
    after 0 -> lists:reverse(Seen)
    end.

%% A mistake in the call is reported at the call, by name, before anything starts.
start_errors_test_() ->
    {timeout, 60, fun() -> watched_fixture(fun start_errors/2) end}.

start_errors(Root, Temp) ->
    Start = fun(Options) -> zev_dev:start(zev_dev_fixture, Root, Options) end,
    ?assertError({invalid_option, dev, options, {unknown_keys, [reload, transport]}},
        Start(#{transport => sse, reload => true})),
    ?assertError({invalid_option, dev, options, expected_map}, Start([{browser_reload, false}])),
    ?assertError({invalid_option, dev, browser_reload, expected_boolean}, Start(#{browser_reload => no})),
    ?assertError({invalid_option, dev, reload_transport, expected_sse_or_polling},
        Start(#{reload_transport => websocket})),
    ?assertError({invalid_option, dev, source_dir, expected_path}, Start(#{source_dir => 42})),
    %% The folder must be an application's: the one holding its `src`.
    ?assertError({invalid_option, dev, source_dir, expected_directory_with_src},
        Start(#{source_dir => filename:join(Root, "src")})),
    ?assertError({invalid_option, dev, source_dir, expected_directory_with_src},
        Start(#{source_dir => unicode:characters_to_binary(filename:join(Temp, "missing"))})),
    %% Without the option, the folder is worked out from the project root.
    ?assertError({invalid_option, dev, source_dir, expected_directory_with_src},
        zev_dev:start(zev_dev_fixture, Temp)),
    ok = application:stop(zev_dev_fixture),
    ?assertEqual({error, {not_started, zev_dev_fixture}}, Start(#{browser_reload => false})),
    {ok, _} = application:ensure_all_started(zev_dev),
    ?assertEqual({error, not_found}, zev_dev:status(zev_dev_fixture)),
    %% Nothing is left behind to get in the way of the corrected call.
    {ok, _} = application:ensure_all_started(zev_dev_fixture),
    {ok, _} = Start(#{browser_reload => false}),
    ?assertMatch(#{result := ready}, zev_dev:status(zev_dev_fixture)).

%% Runs `Fun(Root, Temp)` with the fixture application started from an empty
%% project in `Root`; `Temp` is its unwatched parent. `Fun` starts the watcher.
watched_fixture(Fun) ->
    Temp = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-watch-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Root = filename:join(Temp, "zev_dev_fixture"),
    Ebin = filename:join(Root, "ebin"),
    [ok = filelib:ensure_dir(filename:join([Root, Dir, "unused"])) ||
        Dir <- ["ebin", "src", "priv/views", "priv/static", "priv/public"]],
    true = code:add_patha(Ebin),
    ok = application:load({application, zev_dev_fixture, [{vsn, "test"},
        {modules, [zev_dev_fixture]}, {applications, [kernel, stdlib, zev]},
        {mod, {zev_application, zev_dev_fixture}}]}),
    application:set_env(zev_dev, fixture_directory, {Root, list}),
    try
        {ok, _} = application:ensure_all_started(zev_dev_fixture),
        Fun(Root, Temp)
    after
        %% A failing test may already have lost the watcher or its supervisor.
        try zev_dev:stop(zev_dev_fixture) catch _:_ -> ok end,
        application:stop(zev_dev_fixture), application:unload(zev_dev_fixture),
        application:unset_env(zev_dev, fixture_directory),
        code:del_path(Ebin), file:del_dir_r(Temp)
    end.

watcher() ->
    {zev_dev_fixture, Pid, _, _} =
        lists:keyfind(zev_dev_fixture, 1, supervisor:which_children(zev_dev_sup)),
    Pid.

await_status(Result, Tries) ->
    await(fun() -> maps:get(result, zev_dev:status(zev_dev_fixture)) =:= Result end, Tries).

await(_, 0) -> error(await_timeout);
await(Condition, Tries) ->
    case Condition() of
        true -> ok;
        false -> timer:sleep(25), await(Condition, Tries - 1)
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

stalled_compiler_test_() ->
    {timeout, 30, fun() -> watched_fixture(fun stalled_compiler/2) end}.

stalled_compiler(Root, Temp) ->
    Exe = filename:join(Temp, "bin/rebar3"),
    Source = filename:join(Root, "src/probe.erl"),
    Ready = filename:join(Root, "started"),
    ok = filelib:ensure_dir(Exe),
    ok = file:write_file(Exe, ~"""
        #!/bin/sh
        if test -f started; then touch retried; exit 1; fi
        trap '' TERM
        (sleep 2; touch orphan) &
        touch started
        wait
        """),
    ok = file:change_mode(Exe, 8#755),
    Path = os:getenv("PATH"),
    true = os:putenv("PATH", filename:dirname(Exe) ++ ":" ++ Path),
    try
        {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
        ok = file:write_file(Source, ~"first"),
        await_file(Ready, 400),
        #{build := #{port := Port}} = sys:get_state(Watcher),
        Watcher ! {build_timeout, make_ref()},
        ?assertMatch(#{result := compiling}, zev_dev:status(zev_dev_fixture)),
        Watcher ! {build_timeout, Port},
        await_status(compile_error, 400),
        ?assertEqual(undefined, erlang:port_info(Port)),
        ?assertEqual(Watcher, watcher()),
        ok = file:write_file(Source, ~"second"),
        await_file(filename:join(Root, "retried"), 400),
        timer:sleep(2100),
        ?assertNot(filelib:is_file(filename:join(Root, "orphan"))),
        ?assert(is_process_alive(whereis(zev_dev_fixture)))
    after
        os:putenv("PATH", Path)
    end.

reload_failures_test_() ->
    {timeout, 50, fun() -> watched_fixture(fun reload_failures/2) end}.

reload_failures(Root, Temp) ->
    Path = os:getenv("PATH"),
    Source = filename:join(Root, "src/zev_dev_onload_probe.erl"),
    Bin = filename:join(Temp, "bin"),
    Exe = filename:join(Bin, "rebar3"),
    ok = filelib:ensure_dir(Exe),
    {ok, Watcher} = zev_dev:start(zev_dev_fixture, Root, #{browser_reload => false}),
    Original = whereis(zev_dev_fixture),
    try
        true = os:putenv("PATH", Bin),
        ok = file:write_file(Source, ~"first"),
        await_status(compile_error, 300),
        ?assertEqual(Original, whereis(zev_dev_fixture)),
        %% Simulate a successful build followed by a bad application setting.
        ok = file:write_file(Exe, ~"#!/bin/sh\nexit 0\n"),
        ok = file:change_mode(Exe, 8#755),
        ok = application:unset_env(zev_dev, fixture_directory),
        ok = file:write_file(Source, ~"second"),
        await_status(startup_error, 300),
        ?assertEqual(undefined, whereis(zev_dev_fixture)),
        ok = application:set_env(zev_dev, fixture_directory, {Root, list}),
        ok = file:write_file(Source, ~"third"),
        await_status(ready, 300),
        ?assert(is_pid(whereis(zev_dev_fixture))),
        ?assertNotEqual(Original, whereis(zev_dev_fixture)),
        %% Modules with on_load cannot participate in code:atomic_load/1.
        %% Finish the fake build before a poll can observe the source edit.
        Probe = filename:join(Temp, filename:basename(Source)),
        ok = file:write_file(Probe, ~"""
            -module(zev_dev_onload_probe).
            -on_load(init/0).
            init() -> ok.
            """),
        {ok, zev_dev_onload_probe} = compile:file(Probe, [{outdir, filename:join(Root, "ebin")}]),
        ok = file:rename(Probe, Source),
        await_status(restart_required, 300),
        ?assertEqual(false, code:is_loaded(zev_dev_onload_probe)),
        ?assert(is_pid(whereis(zev_dev_fixture))),
        ?assertEqual(Watcher, watcher())
    after
        os:putenv("PATH", Path),
        application:set_env(zev_dev, fixture_directory, {Root, list})
    end.
