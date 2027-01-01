%% Development only. Application workers restart; the shell and dependencies stay up.
-module(zev_dev).
-moduledoc """
Development watcher for an already running OTP application.

Start with `start/2` in a development shell or through `zev server`. Hashes files,
waits for stable saves, and runs `rebar3` from the project root. Erlang changes
restart application workers while preserving VM/dependencies; supported
template/asset changes refresh site resources without worker restarts.

Erlang and Tailwind compilers have three minutes each. On timeout the watcher
stops the compiler group and waits for exit before accepting a new build.
If exit cannot be confirmed, check for remaining children and restart the watcher.
Compile failures retain running code; resource failures retain working snapshots.
A confirmed timeout reports `compile_error`. Edit a watched file to retry.
A watched file that cannot be read for a moment (an editor replacing it, a
half-saved `tailwind.config`) is reported once and read again on every poll; a build
finishing at that moment is not applied but repeated once the files read again.
Restart failure may leave the application stopped: inspect `status/1`/logs.
Build settings changes require a full development-server restart: the project
root's `rebar.config`, `rebar.config.script` and `rebar.lock`, the application
folder's own `rebar.config` and `rebar.config.script` in an umbrella project, its
`tailwind.config`, and `src/*.app.src`. A file with one of those names anywhere
else is an ordinary watched file.
Not a production deployment or hot-upgrade mechanism.
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-include_lib("kernel/include/file.hrl").
-export([start/2, start/3, stop/1, status/1, start_link/3, snapshot/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

%% How long one rebar3 or Tailwind run may take before it is stopped.
-define(BUILD_DEADLINE, 180000).

-doc "Starts a watcher with browser reload enabled over SSE; see `start/3`.".
start(App, Root) -> start(App, Root, #{}).
-doc """
Starts a supervised watcher for an already running application atom.
`Root` is the Rebar project directory. Options:

- `browser_reload`: boolean, default `true`; integration requires `zev_application`.
- `reload_transport`: `sse` (default) or `polling`.
- `source_dir`: application directory; defaults to `Root` if it contains `src/`,
  otherwise `Root/apps/APP`.

Starts `zev_dev` dependencies; returns `{ok, Pid}`, `{error, {not_started, App}}`
when the application is not running, or a supervisor error such as
`{error, {already_started, Pid}}` for a second watcher of one application.

A mistake in `Options` raises `{invalid_option, dev, Key, Reason}` before
anything starts:

- `options`: `expected_map`, or `{unknown_keys, Keys}` with the sorted keys.
- `browser_reload`: `expected_boolean`.
- `reload_transport`: `expected_sse_or_polling`.
- `source_dir`: `expected_path` for anything but a file name, or
  `expected_directory_with_src` when the directory, given or worked out from
  `Root`, has no `src` directory in it.

Recompilation requires `rebar3` on PATH. End the session with `stop/1`.
""".
start(App, Root, Options) when is_atom(App) ->
    ok = zev_options:allowed(Options, [browser_reload, reload_transport, source_dir], dev),
    ok = zev_options:require(is_boolean(maps:get(browser_reload, Options, true)),
        dev, browser_reload, expected_boolean),
    ok = zev_options:require(lists:member(maps:get(reload_transport, Options, sse), [sse, polling]),
        dev, reload_transport, expected_sse_or_polling),
    _ = source(App, path(Root), Options),
    %% Checked here as well as in the watcher: the supervisor wraps a failure to
    %% start in its own report of the child, which hides the reason.
    case lists:keymember(App, 1, application:which_applications()) of
        true ->
            {ok, _} = application:ensure_all_started(zev_dev),
            supervisor:start_child(zev_dev_sup, #{id => App,
                start => {?MODULE, start_link, [App, filename:absname(Root), Options]}});
        false -> {error, {not_started, App}}
    end.
-doc """
Stops/removes the watcher, disables browser reload, and cleans any active build
without stopping the application. Returns `ok` or supervisor error, including
`{error, not_found}` for unknown children. Requires a running `zev_dev` supervisor.
""".
stop(App) ->
    case supervisor:terminate_child(zev_dev_sup, App) of
        ok -> supervisor:delete_child(zev_dev_sup, App);
        Error -> Error
    end.
-doc """
Returns `#{app => App, source => Directory, result => State}`, or
`{error, not_found}` when no watcher is running for `App`. States: `ready`,
`compiling`, `compile_error`, `resource_error`, `startup_error`, `reload_error`,
`restart_required`. Describes the last operation, not server health; inspect logs
for causes.

Returns `{error, timeout}` when the watcher does not answer within five seconds.
It applies a build itself, so it is busy while the application stops and starts
again; ask again later. Requires a running `zev_dev` supervisor.
""".
status(App) ->
    case lists:keyfind(App, 1, supervisor:which_children(zev_dev_sup)) of
        {App, Pid, _, _} when is_pid(Pid) ->
            try gen_server:call(Pid, status)
            catch
                exit:{timeout, _} -> {error, timeout};
                %% Stopped, or being restarted, between the lookup and the call.
                exit:_ -> {error, not_found}
            end;
        _ -> {error, not_found}
    end.
-doc false.
start_link(App, Root, Options) ->
    gen_server:start_link(?MODULE, {App, path(Root), Options}, []).

-doc false.
init({App, Root, Options}) ->
    process_flag(trap_exit, true),
    true = lists:keymember(App, 1, application:which_applications()),
    Source = source(App, Root, Options),
    Ebin = filename:join(code:lib_dir(App), "ebin"),
    %% Starting must not depend on every file being readable at this instant;
    %% without a snapshot, the first poll that reads the files sets the baseline.
    {Initial, Problem} = try {snapshot(Root, Source, App), undefined} catch Class:Reason ->
        notice("could not inspect files (~p:~tp); retrying.", [Class, Reason]),
        {undefined, {Class, Reason}}
    end,
    Modules = [M || {M, _, _} <- beams(Ebin)],
    %% Keep the last working app callable while its build artifacts are rebuilt.
    ok = code:ensure_modules_loaded(Modules),
    Browser = case {maps:get(browser_reload, Options, true), application:get_key(App, mod)} of
        {true, {ok, {zev_application, Module}}} -> ok = zev_dev_browser:enable(Module, maps:get(reload_transport, Options, sse)), Module;
        _ -> false
    end,
    notice("watching ~ts. Templates/assets preserve state; code changes restart the app. Browser reload: ~p.", [Source, Browser =/= false]),
    timer(),
    {ok, #{app => App, root => Root, source => Source, ebin => Ebin,
        modules => Modules, initial => Initial, applied => Initial, seen => Initial, pending => undefined,
        build => undefined, result => ready, browser => Browser, problem => Problem}}.

-doc false.
handle_call(status, _, State) -> {reply, maps:with([result, app, source], State), State}.
-doc false.
handle_cast(_, State) -> {noreply, State}.
-doc false.
%% A file that stays unreadable fails every poll in the same way. Say so once,
%% and again when the problem changes, instead of twice a second.
handle_info(poll, #{problem := Problem} = State) ->
    Next = try poll(State) of
        Polled when Problem =:= undefined -> Polled;
        Polled ->
            notice("files can be inspected again.", []),
            Polled#{problem => undefined}
    catch
        Class:Reason when {Class, Reason} =:= Problem -> State;
        Class:Reason ->
            notice("could not inspect files (~p:~tp); retrying.", [Class, Reason]),
            State#{problem => {Class, Reason}}
    end,
    timer(),
    {noreply, Next};
handle_info({Port, {data, Data}}, #{build := #{port := Port}} = State) ->
    compiler_output(Data),
    {noreply, State};
handle_info({Port, {exit_status, Status}},
        #{build := #{kind := tailwind, port := Port, snapshot := Snap} = Build} = State) ->
    Next = State#{build => undefined, seen => Snap},
    case Status =:= 0 andalso unchanged(Snap, State) of
        true -> {noreply, compile_or_refresh(Snap, Next, Build)};
        unreadable ->
            zev_tailwind:discard(Build),
            {noreply, retry(Next)};
        false when Status =:= 0 ->
            zev_tailwind:discard(Build),
            notice("files changed during compilation; waiting for the next stable save.", []),
            {noreply, Next};
        false ->
            zev_tailwind:discard(Build),
            notice("Tailwind failed; keeping the last working page and styles. Fix and save to retry.", []),
            {noreply, Next#{result => compile_error}}
    end;
handle_info({Port, {exit_status, Status}},
        #{build := #{kind := erlang, port := Port, snapshot := Snap, tailwind := Tailwind}} = State) ->
    Next = State#{build => undefined, seen => Snap},
    case Status of
        0 ->
            case unchanged(Snap, State) of
                true -> {noreply, finish_build(Tailwind, Next, true)};
                unreadable ->
                    discard_tailwind(Tailwind),
                    {noreply, retry(Next)};
                false ->
                    discard_tailwind(Tailwind),
                    notice("files changed during compilation; waiting for the next stable save.", []),
                    {noreply, Next}
            end;
        _ ->
            discard_tailwind(Tailwind),
            notice("compilation failed; the running app is unchanged. Fix and save to retry.", []),
            {noreply, Next#{result => compile_error}}
    end;
handle_info({build_timeout, Port}, #{build := #{port := Port} = Build} = State) ->
    case cancel_build(Build) of
        ok ->
            notice("compilation timed out; keeping the last working build. Edit a watched file to retry.", []),
            {noreply, State#{build => undefined, result => compile_error}};
        timeout ->
            notice("compiler exit unconfirmed. Check for remaining processes before restarting.", []),
            {noreply, State#{build => Build#{kind => cancelled}, result => restart_required}}
    end;
handle_info(_, State) -> {noreply, State}.
-doc false.
terminate(_, #{browser := Browser, build := Build}) ->
    case Browser of false -> ok; _ -> zev_dev_browser:disable(Browser) end,
    _ = cancel_build(Build),
    ok.

cancel_build(undefined) -> ok;
cancel_build(#{port := Port} = Build) ->
    Result = stop_compiler(Port),
    discard_tailwind(maps:get(tailwind, Build, Build)),
    Result.

%% These packages also ship independently. OTP starts a Unix executable
%% port in a new process group. Signal that group (including build helpers),
%% then require port termination before allowing another build.
stop_compiler(Port) ->
    case erlang:port_info(Port, os_pid) of
        undefined -> ok;
        {os_pid, Pid} when Pid > 1 ->
            Ref = monitor(port, Port),
            try
                case erlang:port_info(Port, os_pid) of
                    {os_pid, Pid} -> stop_group(Pid);
                    _ -> ok
                end,
                receive {'DOWN', Ref, port, Port, _} -> ok
                after 2000 -> timeout
                end
            after demonitor(Ref, [flush]) end
    end.

stop_group(Pid) ->
    Id = integer_to_list(Pid),
    {Exe, Args} = case os:type() of
        {win32, _} -> {os:find_executable("taskkill"), ["/PID", Id, "/T", "/F"]};
        _ -> {os:find_executable("kill"), ["-KILL", "-" ++ Id]}
    end,
    try open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout, {args, Args}]) of
        Killer ->
            receive {Killer, {exit_status, _}} -> ok
            after 1000 -> catch port_close(Killer)
            end,
            receive {Killer, {data, _}} -> ok after 0 -> ok end
    catch error:_ -> ok end.

%% The CLI knows the selected app folder. Keep the traditional defaults for
%% callers starting a watcher directly in a flat or umbrella project.
source(App, Root, Options) ->
    Source = case Options of
        #{source_dir := Directory} ->
            Name = try unicode:characters_to_list(Directory) catch error:badarg -> invalid end,
            ok = zev_options:require(is_list(Name), dev, source_dir, expected_path),
            filename:absname(Name);
        #{} ->
            case filelib:is_dir(filename:join(Root, "src")) of
                true -> Root;
                false -> filename:join([Root, "apps", atom_to_list(App)])
            end
    end,
    ok = zev_options:require(filelib:is_dir(filename:join(Source, "src")),
        dev, source_dir, expected_directory_with_src),
    Source.

timer() -> erlang:send_after(500, self(), poll).
notice(Format, Args) -> logger:notice("Ze'ev dev: " ++ Format, Args).

poll(#{build := Build} = State) when Build =/= undefined -> State;
%% No snapshot could be taken at startup, so there is nothing to compare with yet.
poll(#{root := Root, source := Source, app := App, initial := undefined} = State) ->
    Snap = snapshot(Root, Source, App),
    State#{initial => Snap, applied => Snap, seen => Snap};
poll(#{root := Root, source := Source, app := App, seen := Seen, pending := Pending} = State) ->
    Snap = snapshot(Root, Source, App),
    case Snap of
        Seen -> State#{pending => undefined};
        Pending -> changed(Snap, State#{pending => undefined});
        _ -> State#{pending => Snap}
    end.

%% A finished build is applied only to the files it was started from. When they
%% cannot be read at that moment, nothing is known and nothing is applied.
unchanged(Snap, #{root := Root, source := Source, app := App}) ->
    try snapshot(Root, Source, App) =:= Snap
    catch Class:Reason ->
        notice("could not inspect files as the build finished (~p:~tp); the running app is unchanged. The build is repeated once the files can be read.", [Class, Reason]),
        unreadable
    end.

%% Forget what was seen. The next readable snapshot then counts as a change even
%% when it holds exactly the files this build was started from, and the build is
%% repeated; keeping `seen` would make that save look already handled.
retry(State) -> State#{seen => undefined, result => compile_error}.

changed(Snap, #{initial := Initial} = State) ->
    Next = State#{seen => Snap},
    case settings(Initial) =:= settings(Snap) of
        false ->
            notice("build settings or .app.src changed. Stop and restart the server to apply them.", []),
            Next#{result => restart_required};
        true ->
            case filelib:is_regular(filename:join(maps:get(source, State), "tailwind.config")) of
                true -> tailwind(Snap, Next);
                false -> compile_or_refresh(Snap, Next, none)
            end
    end.

compile_or_refresh(Snap, #{applied := Applied} = State, Tailwind) ->
    case sources(Applied) =:= sources(Snap) of
        true -> finish_build(Tailwind, State, false);
        false -> compile(Snap, State, Tailwind)
    end.

tailwind(Snap, #{source := Source} = State) ->
    try
        {module, zev_tailwind} = code:ensure_loaded(zev_tailwind),
        #{port := Port} = Build = zev_tailwind:start(Source),
        erlang:send_after(?BUILD_DEADLINE, self(), {build_timeout, Port}),
        State#{build => Build#{kind => tailwind, snapshot => Snap}, result => compiling}
    catch Class:Reason ->
        notice("Tailwind could not start (~p:~tp); keeping the last working page and styles.", [Class, Reason]),
        State#{result => compile_error}
    end.

finish_build(none, State, true) -> reload(State, true);
finish_build(none, State, false) -> refresh_or_restart(State);
finish_build(Build, State, LoadCode) ->
    try zev_tailwind:publish(Build) of
        ok -> finish_build(none, State, LoadCode)
    catch Class:Reason ->
        discard_tailwind(Build),
        notice("CSS publication failed (~p:~tp); keeping the last working resources.", [Class, Reason]),
        State#{result => resource_error}
    end.
discard_tailwind(none) -> ok;
discard_tailwind(Build) -> zev_tailwind:discard(Build).

refresh_or_restart(#{app := App} = State) ->
    %% Unknown priv resources may be captured by routes/0 (e.g. documentation
    %% snippets). Only configured resource directories and the manifest file
    %% are safe to swap.
    case application:get_key(App, mod) of
        {ok, {zev_application, Module}} ->
            case zev_resources:directories(Module) of
                {ok, Dirs} -> refresh_resources(Module, Dirs, State);
                {error, not_running} -> reload(State, false)
            end;
        _ -> reload(State, false)
    end.

refresh_resources(Module, Dirs, #{app := App, source := Source,
        applied := Applied, seen := Snap} = State) ->
    Roots = [source_directory(D, code:priv_dir(App), filename:join(Source, "priv")) || D <- Dirs],
    HasTailwind = filelib:is_regular(filename:join(Source, "tailwind.config")),
    Assets = filename:join(Source, "assets"),
    Changed = [P || P <- lists:usort(maps:keys(Applied) ++ maps:keys(Snap)),
        maps:get(P, Applied, missing) =/= maps:get(P, Snap, missing),
        %% Private CSS inputs affect the compiled asset, not application state.
        not (HasTailwind andalso within(P, Assets))],
    case lists:all(fun(P) -> lists:any(fun(D) -> within(P, D) end, Roots) end, Changed) of
        true ->
            case zev:reload_resources(Module) of
                ok ->
                    notice("~p resources refreshed; application state preserved.", [App]),
                    State#{applied => Snap, result => ready};
                {error, Reason} ->
                    notice("resource refresh failed: ~tp. Keeping the last working resources; fix and save to retry.", [Reason]),
                    State#{result => resource_error}
            end;
        false -> reload(State, false)
    end.

%% rebar links _build/.../priv to the source app's priv directory. Compare
%% source paths, while retaining support for configured directories inside priv.
source_directory(Dir, BuiltPriv, SourcePriv) ->
    Parts = filename:split(path(Dir)),
    Prefix = filename:split(path(BuiltPriv)),
    case lists:prefix(Prefix, Parts) of
        true -> filename:join([SourcePriv | lists:nthtail(length(Prefix), Parts)]);
        false -> path(Dir)
    end.
within(Path, Directory) ->
    lists:prefix(filename:split(Directory), filename:split(filename:absname(Path))).

compile(Snap, #{root := Root, app := App, modules := Modules} = State, Tailwind) ->
    case os:find_executable("rebar3") of
        false ->
            discard_tailwind(Tailwind),
            notice("rebar3 is missing from PATH; the running app is unchanged.", []),
            State#{result => compile_error};
        Exe ->
            ok = code:ensure_modules_loaded(Modules),
            notice("compiling changed Erlang sources…", []),
            Port = open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout,
                %% Force a clean build of this app: rebar's timestamp cache can miss
                %% a second edit in the same second, even though our hashes notice it.
                {args, ["do", "clean", "--apps", atom_to_list(App) ++ ",", "compile"]}, {cd, Root},
                {env, case Tailwind of none -> []; _ -> [{"ZEV_TAILWIND_SKIP", "1"}] end}]),
            Deadline = erlang:send_after(?BUILD_DEADLINE, self(), {build_timeout, Port}),
            State#{build => #{kind => erlang, port => Port, deadline => Deadline, snapshot => Snap,
                tailwind => Tailwind}, result => compiling}
    end.

reload(#{app := App, ebin := Ebin, modules := Previous, seen := Snap} = State, LoadCode) ->
    try
        Objects = case LoadCode of true -> beams(Ebin); false -> [] end,
        Modules = case LoadCode of true -> [M || {M, _, _} <- Objects]; false -> Previous end,
        %% Never force-purge code or kill a process holding an old code version.
        case not LoadCode orelse lists:all(fun code:soft_purge/1, lists:usort(Previous ++ Modules)) of
            false ->
                notice("an old code version is still in use. Restart the server to reload safely.", []),
                State#{result => restart_required};
            true ->
                case application:stop(App) of ok -> ok; {error, {not_started, App}} -> ok end,
                case code:atomic_load(Objects) of
                    ok ->
                        lists:foreach(fun(M) -> code:delete(M), code:soft_purge(M) end, Previous -- Modules),
                        case application:ensure_all_started(App) of
                            {ok, _} ->
                                notice("~p reloaded.", [App]),
                                State#{modules => Modules, applied => Snap, result => ready};
                            {error, Reason} ->
                                notice("~p could not restart: ~tp. Fix and save to retry; the watcher is still running.", [App, Reason]),
                                State#{modules => Modules, applied => Snap, result => startup_error}
                        end;
                    {error, Reason} ->
                        _ = application:ensure_all_started(App),
                        notice("code could not load: ~tp. Restart the server.", [Reason]),
                        State#{result => restart_required}
                end
        end
    catch Class:Reason0 ->
        notice("reload failed (~p:~tp). Fix and save to retry.", [Class, Reason0]),
        State#{result => reload_error}
    end.

beams(Ebin) ->
    [begin
        {ok, Binary} = file:read_file(Path),
        {ok, {Module, _}} = beam_lib:chunks(Binary, []),
        {Module, Path, Binary}
    end || {Name, Path} <- zev_files:scan(Ebin), filename:extension(Name) =:= <<".beam">>].

%% Content hashes detect rapid saves and editor renames, not just mtime changes.
%% Include .well-known only in resource directories; other hidden entries and
%% symlinks stay excluded. Build output isn't watched.
-doc false.
snapshot(Root0, Source0) -> snapshot(Root0, Source0, undefined).

snapshot(Root0, Source0, App) ->
    Root = path(Root0), Source = path(Source0),
    Tailwind = filename:join(Source, "tailwind.config"),
    HasTailwind = filelib:is_regular(Tailwind),
    %% Manual processors publish into priv; their private inputs must not restart
    %% the app or interrupt requests while a build is running or has failed.
    Directories = ["src", "include", "priv"] ++ case HasTailwind of true -> ["assets"]; false -> [] end,
    Files = lists:flatmap(fun(Dir) ->
        Path = filename:join(Source, Dir),
        case file:read_link_info(Path) of
            {ok, #file_info{type = directory}} -> [P || {_, P} <- zev_files:scan(Path)];
            {error, enoent} -> [];
            {ok, _} -> [];
            {error, Reason} -> error({watch_directory, Path, Reason})
        end
    end, Directories) ++ resource_files(App, Source),
    %% Build settings are these files and no others: a `rebar.lock` saved under
    %% `priv/public` is a public file. In an umbrella project the application's
    %% folder has a `rebar.config` of its own beside the project's.
    Settings = [filename:join(Root, "rebar.lock"), Tailwind | [filename:join(Dir, N) ||
        Dir <- [Root, Source], N <- ["rebar.config", "rebar.config.script"]]],
    Src = filename:join(Source, "src"),
    Output = case HasTailwind of
        true ->
            {module, zev_tailwind} = code:ensure_loaded(zev_tailwind),
            #{output := Relative} = zev_tailwind:config(Source),
            filename:join(Source, Relative);
        false -> undefined
    end,
    maps:from_list([{P, {kind(P, Settings, Src), digest(P)}} ||
        P <- lists:usort(Files ++ Settings), P =/= Output]).

resource_files(App, Source) ->
    Default = [filename:join(Source, "priv/public")],
    Roots = case application:get_key(App, mod) of
        {ok, {zev_application, Module}} ->
            case zev_resources:directories(Module) of
                {ok, Dirs} -> [source_directory(D, code:priv_dir(App),
                    filename:join(Source, "priv")) || D <- Dirs];
                _ -> Default
            end;
        _ -> Default
    end,
    lists:flatmap(fun(Path) ->
        case file:read_link_info(Path) of
            {ok, #file_info{type = directory}} -> [P || {_, P} <- zev_files:scan(Path,
                #{hidden_directories => [~".well-known"]})];
            {ok, #file_info{type = regular}} -> [Path];
            {error, enoent} -> [];
            {ok, _} -> [];
            {error, Reason} -> error({watch_resource, Path, Reason})
        end
    end, Roots).

%% Compare one representation throughout discovery and source/build mapping.
path(Path) -> filename:absname(unicode:characters_to_list(Path)).

digest(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular}} ->
            {ok, Data} = file:read_file(Path), crypto:hash(sha256, Data);
        {error, enoent} -> missing;
        {ok, _} -> ignored;
        {error, Reason} -> error({watch_file, Path, Reason})
    end.
kind(Path, Settings, Src) ->
    case lists:member(Path, Settings) orelse
            (filename:dirname(Path) =:= Src andalso lists:suffix(".app.src", Path)) of
        true -> settings;
        false ->
            case {filename:extension(Path), within(Path, Src) orelse within(Path, filename:join(filename:dirname(Src), "include"))} of
                {".erl", true} -> source;
                {".hrl", true} -> source;
                _ -> resource
            end
    end.
settings(Snap) -> maps:filter(fun(_, {Kind, _}) -> Kind =:= settings end, Snap).
sources(Snap) -> maps:filter(fun(_, {Kind, _}) -> Kind =:= source end, Snap).

%% A compiler can emit arbitrary bytes or split a Unicode character across
%% two port messages. Never replace its exit status with an I/O exception.
compiler_output(Data) ->
    case unicode:characters_to_binary(Data) of
        Data -> io:put_chars(Data);
        _ -> io:put_chars("[non-UTF-8 compiler output omitted]\n")
    end.
