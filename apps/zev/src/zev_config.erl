-module(zev_config).
-moduledoc false.
-compile(warn_missing_doc).
-export([resolve/2, prepare/2, prepare_start/2, priv_dir/1]).

resolve(Module, Overrides) ->
    {Config, _} = prepare(Module, Overrides, inspect), Config.

%% Prepared internals never leak into the public configuration map.
prepare(Module, Overrides) -> prepare(Module, Overrides, compile).
prepare_start(Module, Overrides) -> prepare(Module, Overrides, start).

prepare(Module, Overrides, Mode) when is_atom(Module) ->
    case code:ensure_loaded(Module) of
        {module, Module} -> ok;
        _ -> error({unknown_app_module, Module})
    end,
    case erlang:function_exported(Module, routes, 0) of
        true -> ok;
        false -> error({missing_callback, Module, routes, 0})
    end,
    Priv = priv_dir(Module),
    Defaults = #{port => 8080, ip => {127, 0, 0, 1}, max_body_bytes => 1048576,
        early_errors => text, body_timeout_ms => 5000, idle_timeout_ms => 15000, max_connections => 1024, middleware => [], cors => false,
        request_log => true, startup_log => true, sessions => false, asset_manifest => false,
        error_handler => false, content => #{},
        views => #{directory => filename:join(Priv, "views"), engine => mustache,
                   engines => #{}, layout => false},
        static => #{directory => filename:join(Priv, "static"), prefix => <<"/static">>,
                    public_directory => filename:join(Priv, "public"),
                    max_bytes => 16777216, compress => true, include => []}},
    Declared = case erlang:function_exported(Module, config, 0) of
        true -> Module:config();
        false -> #{}
    end,
    zev_options:allowed(Declared, maps:keys(Defaults), app),
    zev_options:allowed(Overrides, maps:keys(Defaults), startup),
    validate_layer(Declared),
    validate_layer(Overrides),
    Config0 = merge(Defaults, Declared, Defaults),
    %% A valid explicit port takes precedence even if PORT is malformed.
    Config1 = case maps:is_key(port, Overrides) of
        true -> Config0;
        false -> environment(Config0)
    end,
    Config2 = merge(Config1, Overrides, Defaults),
    Config = Config2#{sessions => zev_browser:normalize(maps:get(sessions, Config2))},
    validate(Config),
    BrowserMode = case Mode of start -> {start, maps:get(ip, Config)}; _ -> Mode end,
    {Config, zev_browser:prepare(Module, maps:get(sessions, Config), BrowserMode)}.

priv_dir(Module) ->
    case beam_file(Module) of
        Beam when is_list(Beam) ->
            Ebin = filename:dirname(filename:absname(Beam)),
            Root = case filename:basename(Ebin) of "ebin" -> filename:dirname(Ebin); _ -> Ebin end,
            filename:join(Root, "priv");
        _ -> error({cannot_locate_priv_directory, Module})
    end.

%% `rebar3 eunit --cover` replaces a loaded module with an instrumented copy
%% held in memory, and `code:which/1` then answers `cover_compiled`. The file
%% it was compiled from is still on the code path.
beam_file(Module) ->
    case code:which(Module) of
        cover_compiled -> code:where_is_file(atom_to_list(Module) ++ code:objfile_extension());
        Beam -> Beam
    end.

%% Merge option groups, but treat renderer registrations as atomic entries.
%% Explicit false disables a subsystem; a later map can re-enable it.
merge(Base, Layer, Defaults) ->
    maps:fold(fun
        (Key, Value, Acc) when (Key =:= views orelse Key =:= static), is_map(Value) ->
            Prior = case maps:get(Key, Acc) of M when is_map(M) -> M; false -> maps:get(Key, Defaults) end,
            Combined = maps:merge(Prior, Value),
            WithEngines = case {Key, maps:find(engines, Value)} of
                {views, {ok, Engines}} when is_map(Engines) ->
                    Combined#{engines => maps:merge(maps:get(engines, Prior, #{}), Engines)};
                _ -> Combined
            end,
            Acc#{Key => WithEngines};
        (Key, Value, Acc) -> Acc#{Key => Value}
    end, Base, Layer).

validate_layer(Layer) ->
    maps:foreach(fun
        (error_handler, Handler) -> validate_error_handler(Handler);
        (cors, false) -> ok;
        (cors, Cors) -> validate_cors(Cors);
        (views, false) -> ok;
        (views, Views) ->
            zev_options:allowed(Views, [directory, engine, engines, layout], views),
            case maps:find(engines, Views) of
                {ok, Engines} -> require(is_map(Engines), engines, expected_map);
                error -> ok
            end;
        (static, false) -> ok;
        (static, Static) -> zev_options:allowed(Static, [directory, public_directory, prefix, max_bytes, compress, include], static);
        (_, _) -> ok
    end, Layer).

%% Platforms and env files export PORT with nothing in it, or with a stray
%% space or line ending. A blank value is an unset one; anything else must be
%% an integer once the surrounding whitespace is removed.
environment(Config) ->
    case string:trim(os:getenv("PORT", "")) of
        "" -> Config;
        Value ->
            try list_to_integer(Value) of Port -> Config#{port => Port}
            catch error:badarg -> zev_options:require(false, config, 'PORT', expected_integer)
            end
    end.

validate(Config) ->
    require(not is_map(maps:get(error_handler, Config)) orelse maps:get(views, Config) =/= false,
        error_handler, templates_require_views),
    integer_range(port, maps:get(port, Config), 0, 65535),
    integer_range(max_body_bytes, maps:get(max_body_bytes, Config), 0, infinity),
    require(lists:member(maps:get(early_errors, Config), [text, json]), early_errors, expected_text_or_json),
    integer_range(body_timeout_ms, maps:get(body_timeout_ms, Config), 1, infinity),
    integer_range(idle_timeout_ms, maps:get(idle_timeout_ms, Config), 1, infinity),
    integer_range(max_connections, maps:get(max_connections, Config), 1, infinity),
    Ip = maps:get(ip, Config),
    ValidIp = is_tuple(Ip) andalso case tuple_size(Ip) of
        4 -> lists:all(fun(N) -> is_integer(N) andalso N >= 0 andalso N =< 255 end, tuple_to_list(Ip));
        8 -> lists:all(fun(N) -> is_integer(N) andalso N >= 0 andalso N =< 65535 end, tuple_to_list(Ip));
        _ -> false
    end,
    require(ValidIp, ip, expected_ip_tuple),
    Middleware = maps:get(middleware, Config),
    require(is_list(Middleware) andalso lists:all(fun(M) -> is_function(M, 2) end, Middleware), middleware, expected_middleware_list),
    case maps:get(cors, Config) of
        false -> ok;
        Cors -> validate_cors(Cors)
    end,
    validate_views(maps:get(views, Config)),
    zev_collections:validate(maps:get(content, Config), maps:get(views, Config)),
    require(is_boolean(maps:get(startup_log, Config)), startup_log, expected_boolean),
    case maps:get(request_log, Config) of
        B when is_boolean(B) -> ok;
        Options when is_map(Options) -> _ = zev_request_log:middleware(Options), ok;
        _ -> require(false, request_log, expected_boolean_or_map)
    end,
    validate_static(maps:get(static, Config)),
    validate_manifest(maps:get(asset_manifest, Config), maps:get(static, Config)).

validate_manifest(false, _) -> ok;
validate_manifest(Options, Static) ->
    zev_options:allowed(Options, [file, base], asset_manifest),
    File = maps:get(file, Options, undefined),
    zev_options:require((is_list(File) andalso File =/= []) orelse
        (is_binary(File) andalso byte_size(File) > 0), asset_manifest, file, expected_path),
    case code:ensure_loaded(zev_asset_manifest) of
        {module, zev_asset_manifest} -> ok;
        _ -> error({missing_dependency, zev_asset_manifest})
    end,
    case maps:find(base, Options) of
        {ok, Base} -> zev_asset_manifest:validate_base(Base);
        error when Static =/= false -> ok;
        error -> zev_options:require(false, asset_manifest, base, required_when_static_disabled)
    end.

validate_cors(Options) when is_map(Options) ->
    case code:ensure_loaded(zev_cors) of
        {module, zev_cors} -> _ = zev_cors:early_error_headers(Options), ok;
        _ -> error({missing_dependency, zev_cors})
    end;
validate_cors(_) -> require(false, cors, expected_map_or_false).

validate_views(false) -> ok;
validate_views(Views) ->
    zev_options:allowed(Views, [directory, engine, engines, layout], views),
    directory(views, maps:get(directory, Views)),
    require(is_atom(maps:get(engine, Views)), engine, expected_atom),
    Layout = maps:get(layout, Views),
    require(is_atom(Layout) orelse is_binary(Layout), layout, expected_atom_binary_or_false),
    Engines = maps:get(engines, Views),
    require(is_map(Engines), engines, expected_map),
    maps:foreach(fun(Alias, Registration) ->
        Valid = case Registration of
            {Module, Options} -> is_atom(Alias) andalso is_atom(Module) andalso is_map(Options);
            _ -> false
        end,
        zev_options:require(Valid, views, engines, expected_renderer_registration)
    end, Engines).

validate_static(false) -> ok;
validate_static(Static) ->
    zev_options:allowed(Static, [directory, public_directory, prefix, max_bytes, compress, include], static),
    directory(static, maps:get(directory, Static)),
    case maps:get(public_directory, Static) of
        false -> ok;
        PublicDirectory ->
            zev_options:require((is_list(PublicDirectory) andalso PublicDirectory =/= []) orelse
                (is_binary(PublicDirectory) andalso byte_size(PublicDirectory) > 0),
                static, public_directory, expected_path_or_false)
    end,
    zev_options:require(is_boolean(maps:get(compress, Static)), static, compress, expected_boolean),
    Included = maps:get(include, Static),
    zev_options:require(is_list(Included) andalso
        lists:all(fun(Fun) -> is_function(Fun, 0) end, Included),
        static, include, expected_asset_function_list),
    Max = maps:get(max_bytes, Static),
    zev_options:require(is_integer(Max) andalso Max >= 0,
        static, max_bytes, {expected_integer_range, 0, infinity}),
    Prefix = maps:get(prefix, Static),
    zev_options:require(is_binary(Prefix) andalso
        re:run(Prefix, ~B"^(/[a-zA-Z0-9_-]+)+\z", [{capture, none}]) =:= match, static, prefix, expected_path_prefix).

directory(Scope, Path) ->
    zev_options:require((is_list(Path) andalso Path =/= []) orelse
        (is_binary(Path) andalso byte_size(Path) > 0), Scope, directory, expected_path).

integer_range(Key, Value, Min, Max) ->
    require(is_integer(Value) andalso Value >= Min andalso (Max =:= infinity orelse Value =< Max),
        Key, {expected_integer_range, Min, Max}).

require(Test, Key, Reason) -> zev_options:require(Test, config, Key, Reason).

validate_error_handler(Templates) when is_map(Templates) ->
    require(map_size(Templates) > 0 andalso lists:all(fun({Status, Name}) ->
        lists:member(Status, [400, 404, 405, 500]) andalso is_binary(Name) andalso Name =/= <<>>
    end, maps:to_list(Templates)), error_handler, expected_error_templates);
validate_error_handler(Handler) ->
    require(Handler =:= false orelse is_function(Handler, 1), error_handler,
        expected_handler_or_false).
