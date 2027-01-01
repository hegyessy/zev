%% Package boundaries and lockfiles are data, read as Erlang terms.
-module(zev_tool_distribution).
-export([packages/0, apps/1, locked_versions/1, locked/2, requirements/3, closure/2, metadata/3, run/3, run/4]).

packages() ->
    Cowboy = ["cowboy", "cowlib", "ranch"],
    Web = ["zev_web", "zev_router", "zev_http", "zev_channels" | Cowboy],
    Mustache = ["zev_mustache", "zev_files", "zev_view", "zev_http", "bbmustache"],
    Zev = lists:usort(["zev" | Web ++ Mustache]),
    maps:map(fun(_, Names) -> lists:usort(Names) end, #{
        "zev_router" => ["zev_router"],
        "zev_channels" => ["zev_channels"],
        "zev_relay" => ["zev_relay"],
        "zev_tracker" => ["zev_tracker"],
        "zev_websocket" => ["zev_websocket", "zev_channels" | Cowboy],
        "zev_html" => ["zev_html"],
        "zev_live" => ["zev_live", "zev_session", "zev_csrf" | Web],
        "zev_asset_manifest" => ["zev_asset_manifest"],
        "zev_static" => ["zev_static", "zev_router"],
        "zev_http" => ["zev_http"], "zev_files" => ["zev_files"],
        "zev_cli" => ["zev_cli"], "zev_tailwind" => ["zev_tailwind"],
        "zev_view" => ["zev_view", "zev_http"], "zev_web" => Web,
        "zev_mustache" => Mustache,
        "zev_markdown" => ["zev_markdown", "zev_files", "zev_view", "zev_http", "mork",
            "gleam_stdlib", "gleam_regexp", "splitter", "casefold"],
        "zev" => Zev, "zev_dev" => ["zev_dev" | Zev],
        "zev_firestore" => ["zev_firestore"],
        "zev_frontmatter" => ["zev_frontmatter", "yamerl"],
        "zev_content" => ["zev_content", "zev_view", "zev_http", "zev_files", "zev_router"],
        "zev_supabase_web" => ["zev_supabase_web", "zev_supabase", "zev_http", "zev_session", "zev_env"],
        "zev_supabase" => ["zev_supabase"], "zev_env" => ["zev_env"], "zev_session" => ["zev_session", "zev_http"],
        "zev_session_mnesia" => ["zev_session_mnesia", "zev_session", "zev_http"],
        "zev_session_redis" => ["zev_session_redis", "zev_session", "zev_http", "eredis"],
        "zev_csrf" => ["zev_csrf", "zev_session", "zev_http"],
        "zev_cors" => ["zev_cors", "zev_http"], "zev_webauthn" => ["zev_webauthn"],
        "zev_passkey" => ["zev_passkey", "zev_webauthn", "zev_session", "zev_http", "zev_html"],
        "zev_surrealdb" => ["zev_surrealdb"],
        "zev_store" => ["zev_store"],
        "zev_libsql" => ["zev_libsql", "zev_store"],
        "zev_sqlite" => ["zev_sqlite", "zev_store", "esqlite"],
        "zev_postgres" => ["zev_postgres", "zev_store", "epgsql"]}).

apps(Directory) ->
    Paths = filelib:wildcard(filename:join(Directory, "_build/default/lib/**/ebin/*.app")),
    lists:usort([begin
        {ok, [{application, Name, _}]} = file:consult(Path), atom_to_list(Name)
    end || Path <- Paths]).

locked_versions(Directory) ->
    {ok, [Lock | _]} = file:consult(filename:join(Directory, "rebar.lock")),
    Locks = case Lock of
        {"1.2.0", Dependencies} -> Dependencies;
        Dependencies when is_list(Dependencies) -> Dependencies
    end,
    lists:sort([begin
        {pkg, Name, Version} = Source,
        {binary_to_list(Name), binary_to_list(Version)}
    end || {Name, Source, _Depth} <- Locks, zev(Name)]).

locked(Directory, Version) ->
    Expected = binary_to_list(Version),
    [Expected] = lists:usort([V || {_, V} <- locked_versions(Directory)]), ok.

%% The app itself declares these packages at the current release.
requirements(Directory, Version, Names) ->
    {ok, Config} = file:consult(filename:join(Directory, "rebar.config")),
    Requirement = "~> " ++ binary_to_list(Version), Dependencies = proplists:get_value(deps, Config),
    [{Name, Requirement} = lists:keyfind(Name, 1, Dependencies) || Name <- Names], ok.

%% Exactly the expected applications; every Ze'ev one comes from the registry,
%% transitives included, and all share one version.
closure(Directory, Expected) ->
    Expected = apps(Directory),
    Locks = locked_versions(Directory),
    %% A consumer may itself be named zev_*. Only framework packages need locks.
    Packages = packages(),
    ExpectedZev = [Name || Name <- Expected, maps:is_key(Name, Packages)],
    ExpectedZev = [Name || {Name, _} <- Locks],
    [_] = lists:usort([Version || {_, Version} <- Locks]),
    ok.

zev(<<"zev">>) -> true;
zev(<<"zev_", _/binary>>) -> true;
zev(_) -> false.

metadata(Root, Args, Env) ->
    #{status := 0, stdout := Json} = zev_tool_process:capture(["escript",
        filename:join(Root, "scripts/release_metadata"), "--json" | Args],
        #{cwd => Root, env => Env}, 180000),
    json:decode(Json).

run(Args, Cwd, Env) ->
    run(Args, Cwd, Env, 1800000).

run(Args, Cwd, Env, Timeout) ->
    ct:pal("Running ~tp in ~ts", [Args, Cwd]),
    case zev_tool_process:run(Args, #{cwd => Cwd, env => Env}, Timeout) of
        {0, Output} -> ct:log("~ts", [Output]), Output;
        {Status, Output} -> error({command_failed, Args, Status, Output})
    end.
