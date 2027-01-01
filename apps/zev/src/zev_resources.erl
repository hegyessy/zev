%% One resource owner per site. Routes/configuration are captured once so a
%% template or asset edit cannot recreate middleware closures or their secrets.
-module(zev_resources).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([version/1]).
-export([init_registry/0, start_link/3, start_link/4, handler/1, reload/1, directories/1, set_overlay/2, clear_overlay/1]).
-export([register_name/2, unregister_name/1, whereis_name/1, send/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

%% Keep the existing via-name interface; registry lifecycle is independent of
%% resource snapshots and supports sites owned by other supervision trees.
init_registry() -> zev_registry:start_link().
start_link(Module, Routes, Config) ->
    start_link(Module, Routes, Config, zev_browser:prepare(Module, maps:get(sessions, Config))).
start_link(Module, Routes, Config, Browser) ->
    gen_server:start_link({via, ?MODULE, Module}, ?MODULE, {Module, Routes, Config, Browser}, []).

handler(Module) ->
    fun(Ctx) ->
        %% Read once: an in-flight request keeps its complete previous snapshot.
        %% persistent_term avoids copying compiled templates out of ETS per request.
        case persistent_term:get({?MODULE, Module}, undefined) of
            undefined -> zev_http:text(503, ~"Service Unavailable");
            {Version, App} -> serve(Module, Ctx, App, Version)
        end
    end.

serve(Module, Ctx, App, Version) ->
    case persistent_term:get({?MODULE, overlay, Module}, undefined) of
        {Owner, Overlay} ->
            case is_process_alive(Owner) of
                true -> Overlay(Ctx, App, Version);
                false -> App(Ctx)
            end;
        undefined -> App(Ctx)
    end.

reload(Module) -> call(Module, reload).
directories(Module) -> call(Module, directories).
call(Module, Request) ->
    case whereis_name(Module) of
        undefined -> {error, not_running};
        Pid -> gen_server:call(Pid, Request, infinity)
    end.

init({Module, Routes, Config, Browser}) ->
    process_flag(trap_exit, true),
    try zev_setup:compile_routes(Module, Routes, Config, Browser) of
        App ->
            publish(Module, App),
            {ok, #{module => Module, routes => Routes, config => Config, browser => Browser}}
    catch Class:Reason:Stack ->
        persistent_term:erase({?MODULE, Module}),
        ok = zev_errors:log_startup(Module, Class, Reason, Stack),
        erlang:raise(Class, Reason, Stack)
    end.
handle_call(reload, _, #{module := Module, routes := Routes, config := Config, browser := Browser} = State) ->
    Result = try
        App = zev_setup:compile_routes(Module, Routes, Config, Browser),
        publish(Module, App),
        ok
    catch Class:Reason -> {error, {Class, Reason}}
    end,
    {reply, Result, State};
handle_call(directories, _, #{module := Module, config := Config} = State) ->
    Dirs = [filename:absname(D) || Key <- [views, static],
        #{directory := D} <- [maps:get(Key, Config)]],
    Public = case maps:get(static, Config) of
        #{public_directory := D} when D =/= false -> [filename:absname(D)];
        _ -> []
    end,
    Manifest = case maps:get(asset_manifest, Config, false) of
        false -> [];
        #{file := File} -> [filename:absname(File)]
    end,
    Content = zev_collections:directories(Module, Config),
    {reply, {ok, lists:usort(Dirs ++ Public ++ Manifest ++ Content)}, State}.
handle_cast(_, State) -> {noreply, State}.
handle_info(_, State) -> {noreply, State}.
terminate(_, #{module := Module}) -> persistent_term:erase({?MODULE, Module}), ok.

register_name(Module, Pid) ->
    zev_registry:register_name(Module, Pid).
unregister_name(Module) -> zev_registry:unregister_name(Module).
whereis_name(Module) -> zev_registry:whereis_name(Module).
send(Module, Message) ->
    case whereis_name(Module) of
        undefined -> error(badarg);
        Pid -> Pid ! Message, Pid
    end.

%% Internal hook for optional tooling; the core has no dependency on zev_dev.
set_overlay(Module, Overlay) when is_function(Overlay, 3) ->
    persistent_term:put({?MODULE, overlay, Module}, {self(), Overlay}), ok.
clear_overlay(Module) ->
    case persistent_term:get({?MODULE, overlay, Module}, undefined) of
        {Owner, _} when Owner =:= self() -> persistent_term:erase({?MODULE, overlay, Module}), ok;
        _ -> ok
    end.
version(Module) ->
    {Version, _} = persistent_term:get({?MODULE, Module}),
    Version.

publish(Module, App) ->
    Version = binary:encode_hex(crypto:strong_rand_bytes(16)),
    persistent_term:put({?MODULE, Module}, {Version, App}),
    zev_events:publish({zev_resources, Module}).
