%% Assembly is internal to the default bundle, not copied into each app.
-module(zev_setup).
-moduledoc false.
-compile(warn_missing_doc).
-export([compile/2, compile_routes/3, compile_routes/4, prepare/4, routes/3]).

compile(Module, Config) ->
    compile_routes(Module, Module:routes(), Config).

compile_routes(Module, Routes, Config) ->
    compile_routes(Module, Routes, Config, zev_browser:prepare(Module, maps:get(sessions, Config))).

compile_routes(Module, Routes, Config, Browser) ->
    {App, _} = prepare(Module, Routes, Config, Browser),
    App.

%% Exporting consumes the same prepared routes and snapshots as rendering.
prepare(Module, Routes, Config, #{context := BrowserContext}) ->
    Static = maps:get(static, Config),
    {AssetRoutes, Assets} = zev_assets:prepare(Static, maps:get(asset_manifest, Config, false)),
    {CollectionEngines, CollectionRoutes} = zev_collections:prepare(Module, Config),
    AllRoutes = Routes ++ CollectionRoutes ++ AssetRoutes,
    AssetContext = fun(Ctx, Next) -> Next(Ctx#{assets => Assets}) end,
    View = case maps:get(views, Config) of
        false -> [];
        Views ->
            Prepared = view_config(Views, CollectionEngines, Assets),
            Middleware = zev_view:middleware(Prepared),
            check_templates(Prepared, maps:get(error_handler, Config)),
            [Middleware]
    end,
    Logging = case maps:get(request_log, Config) of
        false -> [];
        true -> [zev_request_log:middleware()];
        Options -> [zev_request_log:middleware(Options)]
    end,
    Cors = case maps:get(cors, Config) of
        false -> [];
        CorsOptions -> [zev_cors:middleware(CorsOptions)]
    end,
    ErrorHandler = error_handler(maps:get(error_handler, Config), [AssetContext | View]),
    App = zev_web:compile(AllRoutes,
        Logging ++ [AssetContext, BrowserContext] ++ Cors ++ maps:get(middleware, Config) ++ View,
        #{error_handler => ErrorHandler}),
    {App, #{assets => [Path || {get, Path, _} <- AssetRoutes],
        collections => CollectionEngines}}.

%% Only the bundled renderer promises a complete inventory at preparation.
%% Never run a route or an application callback to discover a template name.
check_templates(#{engine := Engine, engines := Engines, layout := Layout}, Errors) ->
    case maps:find(Engine, Engines) of
        {ok, {zev_mustache, #{templates := Templates}}} ->
            Names = case is_map(Errors) of true -> maps:values(Errors); false -> [] end,
            lists:foreach(fun(Name) ->
                case is_binary(Name) andalso not maps:is_key(Name, Templates) of
                    true -> error({unknown_template, Name});
                    false -> ok
                end
            end, [Layout | Names]);
        _ -> ok
    end.

error_handler(false, _) -> false;
error_handler(Templates, Middleware) when is_map(Templates) ->
    zev_http:pipeline(Middleware, fun(#{error := #{status := Status} = Error} = Ctx) ->
        case maps:find(Status, Templates) of
            {ok, Name} -> zev:render(Ctx, Status, Name, Error);
            error -> default
        end
    end);
error_handler(Handler, Middleware) -> zev_http:pipeline(Middleware, Handler).

routes(Module, Routes, Config) ->
    {_, CollectionRoutes} = zev_collections:prepare(Module, Config),
    {AssetRoutes, _} = zev_assets:prepare(maps:get(static, Config),
        maps:get(asset_manifest, Config, false)),
    zev_web:routes(Routes ++ CollectionRoutes ++ AssetRoutes).

view_config(#{directory := Directory, engines := Custom} = Views, CollectionEngines, Assets) ->
    Engines = case maps:is_key(mustache, Custom) of
        true -> Custom;
        false -> Custom#{mustache => {zev_mustache, #{}}}
    end,
    Prepared = maps:map(fun(Name, {Module, Options}) ->
        try
            {module, Module} = code:ensure_loaded(Module),
            Loaded = case erlang:function_exported(Module, prepare, 2) of
                true -> Module:prepare(Directory, Options);
                false -> Options
            end,
            true = is_map(Loaded),
            %% A commit-pinned bundle can still use the last tagged renderer.
            case Module =:= zev_mustache andalso erlang:function_exported(Module, with_assets, 2) of
                true -> {Module, Module:with_assets(Loaded, Assets)};
                false -> {Module, Loaded}
            end
        catch Class:Reason:Stack ->
            erlang:raise(Class, {renderer_prepare_failed, Name, Module, Reason}, Stack)
        end
    end, Engines),
    (maps:with([engine, layout], Views))#{engines => maps:merge(Prepared, CollectionEngines)}.
