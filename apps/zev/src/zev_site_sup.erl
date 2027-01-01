-module(zev_site_sup).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(supervisor).
-export([start_link/2, init/1]).

start_link(Module, Overrides) -> supervisor:start_link(?MODULE, {Module, Overrides}).

init({Module, Overrides}) ->
    try init_site(Module, Overrides)
    catch Class:Reason:Stack ->
        ok = zev_errors:log_startup(Module, Class, Reason, Stack),
        erlang:raise(Class, Reason, Stack)
    end.

init_site(Module, Overrides) ->
    {Config, Browser} = zev_config:prepare_start(Module, Overrides),
    %% Pass resolved options to avoid a second config/0 call or environment
    %% read changing a running site's effective settings during construction.
    Routes = Module:routes(),
    Handler = zev_resources:handler(Module),
    Resources = #{id => zev_resources, start => {zev_resources, start_link, [Module, Routes, Config, Browser]}},
    Children = case erlang:function_exported(Module, children, 0) of
        true -> Module:children();
        false -> []
    end,
    Transport0 = maps:with([port, ip, max_body_bytes, early_errors, body_timeout_ms, idle_timeout_ms, max_connections], Config),
    Transport = case maps:get(cors, Config) of
        false -> Transport0;
        Cors -> Transport0#{early_error_headers => zev_cors:early_error_headers(Cors)}
    end,
    Spec = zev_cowboy:child_spec({zev, Module}, Handler, Transport),
    Listener = Spec#{start => {zev_startup, start_link,
        [Module, maps:get(start, Spec), maps:get(startup_log, Config)]}},
    SessionChildren = maps:get(children, Browser),
    {ok, {#{strategy => one_for_one, intensity => 5, period => 10},
        Children ++ SessionChildren ++ [Resources, Listener]}}.
