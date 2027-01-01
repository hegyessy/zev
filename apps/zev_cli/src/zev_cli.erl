%% The supported interface is the zev command. Erlang exports serve its packaged launcher.
-module(zev_cli).
-moduledoc false.
-compile(warn_missing_doc).
-export([run/2, parse/1, project/1, print_routes/1, version/0]).

version() -> "0.14.0".

run(Args, Bundle) ->
    try execute(parse(Args), Bundle)
    catch
        throw:{cli_error, Message} -> io:format(standard_error, "zev: ~ts~n", [Message]), 1;
        error:Reason -> io:format(standard_error, "zev: ~tp~n", [Reason]), 1
    end.

parse([]) -> help;
parse(["help"]) -> help;
parse(["--help"]) -> help;
parse(["--version"]) -> version;
parse(["new", Name | Flags]) ->
    Options = options(Flags, [dry_run, minimal, tailwind, supabase, local_auth, skills], #{}),
    case Options of
        #{minimal := true, supabase := true} -> fail("Choose either --minimal or --supabase.");
        #{local_auth := true} when not is_map_key(supabase, Options) -> fail("--local-auth requires --supabase.");
        _ -> {new, Name, Options}
    end;
parse(["add", "tailwind" | Flags]) -> {add_tailwind, options(Flags, [dry_run, preflight], #{})};
parse(["add", Library | Flags]) when Library =:= "sessions"; Library =:= "data"; Library =:= "html"; Library =:= "live"; Library =:= "channels"; Library =:= "content"; Library =:= "export" ->
    {add_optional, list_to_existing_atom(Library), options(Flags, [dry_run], #{})};
parse(["skills", Action | Flags]) when Action =:= "install"; Action =:= "update"; Action =:= "remove" ->
    Options = options(Flags, [dry_run, skills], #{}),
    case maps:get(skills, Options, undefined) of
        none -> fail("Use --skills codex, claude, or both for skills commands. Use remove to uninstall.");
        _ -> {skills, list_to_atom(Action), Options}
    end;
parse(["g" | Rest]) -> parse(["generate" | Rest]);
parse(["generate", "page", Name | Flags]) ->
    Options = options(Flags, [dry_run, path, no_route, script, template_only], #{}),
    case {maps:get(template_only, Options, false), maps:get(script, Options, false)} of
        {true, true} -> fail("--template-only cannot be combined with --script. Use an ordinary page module for request-dependent asset URLs.");
        _ -> {page, Name, Options}
    end;
parse(["generate", Kind, Name | Rest]) when Kind =:= "route"; Kind =:= "template";
        Kind =:= "model"; Kind =:= "resource"; Kind =:= "api"; Kind =:= "channel"; Kind =:= "live"; Kind =:= "blog" ->
    {generate, Kind, Name, generate_options(Kind, Rest)};
parse(["server" | Flags]) ->
    Options = options(Flags, [port, no_reload, no_browser_reload, no_shell], #{}),
    case {maps:get(port, Options, undefined), maps:get(no_shell, Options, false)} of
        {"0", false} -> fail("--port 0 requires --no-shell.");
        _ -> {server, Options}
    end;
parse(["console"]) -> {server, #{}};
parse(["routes"]) -> routes;
parse(["doctor"]) -> doctor;
parse(["supabase", "setup" | Flags]) ->
    Options = options(Flags, [apply, dry_run, project_ref, sessions, offline], #{}),
    case {maps:get(apply, Options, false), maps:get(dry_run, Options, false),
            maps:is_key(project_ref, Options)} of
        {true, true, _} -> fail("--apply and --dry-run cannot be combined.");
        {true, _, false} ->
            case maps:get(sessions, Options, false) of
                true -> ok;
                false -> fail("--apply requires --project-ref REF to name the target project.")
            end,
            {supabase_setup, Options};
        _ -> {supabase_setup, Options}
    end;
parse(["upgrade" | Args]) -> {upgrade, upgrade_options("upgrade", Args, #{})};
parse(["registry" | Args]) -> {registry, upgrade_options("registry", Args, #{})};
parse(["test"]) -> {rebar, ["eunit"]};
parse(["build"]) -> {rebar, ["compile"]};
parse(["release"]) -> {rebar, ["as", "prod", "release"]};
parse(["db", Action | Rest]) -> database(Action, Rest);
parse(_) -> fail("Unknown command or arguments. Run zev help.").

upgrade_options(_, [], Options) -> Options;
upgrade_options(Command, ["--dry-run" | Rest], Options) ->
    case maps:is_key(dry_run, Options) of
        true -> fail("--dry-run is repeated. Run zev help.");
        false -> upgrade_options(Command, Rest, Options#{dry_run => true})
    end;
upgrade_options(Command, [[$- | _] = Flag | _], _) ->
    fail(["Unknown ", Command, " option: ", Flag, ". Use zev ", Command, " [VERSION] [--dry-run]."]);
upgrade_options(Command, [Target | Rest], Options) ->
    case maps:is_key(target, Options) of
        true -> fail(["Supply one VERSION. Use zev ", Command, " [VERSION] [--dry-run]."]);
        false -> upgrade_options(Command, Rest, Options#{target => Target})
    end.

generate_options(Kind, Rest) when Kind =:= "model"; Kind =:= "resource" ->
    {Fields, Flags} = lists:splitwith(fun(S) -> not lists:prefix("--", S) end, Rest),
    Allowed = case Kind of
        "model" -> [dry_run, manual_setup];
        "resource" -> [dry_run, path, no_route, manual_database, manual_setup, search, display, with_delete]
    end,
    options(Flags, Allowed, #{fields => Fields});
generate_options("blog", Flags) -> options(Flags, [dry_run, path], #{});
generate_options("api", Flags) -> options(Flags, [dry_run, path, no_route], #{});
generate_options(Kind, Flags) when Kind =:= "channel"; Kind =:= "live" -> options(Flags, [dry_run, path, no_route, manual_setup], #{});
generate_options("route", Flags) -> options(Flags, [dry_run, path, no_route, method], #{});
generate_options("template", Flags) -> options(Flags, [dry_run], #{}).

database(Action, Rest) when Action =:= "status"; Action =:= "setup"; Action =:= "seed" ->
    {db, list_to_atom(Action), options(Rest, [offline, release, config], #{})};
database(Action, [Path | Flags]) when Action =:= "backup"; Action =:= "restore" ->
    case lists:prefix("--", Path) of true -> fail("Supply a backup folder after the command."); false -> ok end,
    Allowed = case Action of "restore" -> [offline, release, config, into]; _ -> [offline, release, config] end,
    Opts = options(Flags, Allowed, #{backup => Path}),
    case Action =:= "restore" andalso not maps:is_key(into, Opts) of
        true -> fail("Restore needs --into NEW_DIRECTORY. Existing databases are never overwritten.");
        false -> {db, list_to_atom(Action), Opts}
    end;
database(_, _) -> fail("Use zev db status, setup, backup FOLDER, restore FOLDER --into NEW_DIRECTORY, or seed.").

options([], _, Acc) -> Acc;
options(["--skills", Target | Rest], Allowed, Acc) ->
    case lists:member(Target, ["codex", "claude", "both", "none"]) of
        true -> option(skills, list_to_atom(Target), Rest, Allowed, Acc);
        false -> fail("--skills must be codex, claude, both, or none (new apps only).")
    end;
options(["--minimal" | Rest], Allowed, Acc) -> option(minimal, true, Rest, Allowed, Acc);
options(["--tailwind" | Rest], Allowed, Acc) -> option(tailwind, true, Rest, Allowed, Acc);
options(["--supabase" | Rest], Allowed, Acc) -> option(supabase, true, Rest, Allowed, Acc);
options(["--local-auth" | Rest], Allowed, Acc) -> option(local_auth, true, Rest, Allowed, Acc);
options(["--script" | Rest], Allowed, Acc) -> option(script, true, Rest, Allowed, Acc);
options(["--template-only" | Rest], Allowed, Acc) -> option(template_only, true, Rest, Allowed, Acc);
options(["--preflight" | Rest], Allowed, Acc) -> option(preflight, true, Rest, Allowed, Acc);
options(["--no-preflight" | Rest], Allowed, Acc) -> option(preflight, false, Rest, Allowed, Acc);
options(["--dry-run" | Rest], Allowed, Acc) -> option(dry_run, true, Rest, Allowed, Acc);
options(["--apply" | Rest], Allowed, Acc) -> option(apply, true, Rest, Allowed, Acc);
options(["--sessions" | Rest], Allowed, Acc) -> option(sessions, true, Rest, Allowed, Acc);
options(["--project-ref", Ref | Rest], Allowed, Acc) -> option(project_ref, Ref, Rest, Allowed, Acc);
options(["--offline" | Rest], Allowed, Acc) -> option(offline, true, Rest, Allowed, Acc);
options(["--release", Path | Rest], Allowed, Acc) -> option(release, Path, Rest, Allowed, Acc);
options(["--config", Path | Rest], Allowed, Acc) -> option(config, Path, Rest, Allowed, Acc);
options(["--into", Path | Rest], Allowed, Acc) -> option(into, Path, Rest, Allowed, Acc);
options(["--no-browser-reload" | Rest], Allowed, Acc) -> option(no_browser_reload, true, Rest, Allowed, Acc);
options(["--no-shell" | Rest], Allowed, Acc) -> option(no_shell, true, Rest, Allowed, Acc);
options(["--no-reload" | Rest], Allowed, Acc) -> option(no_reload, true, Rest, Allowed, Acc);
options(["--no-route" | Rest], Allowed, Acc) -> option(no_route, true, Rest, Allowed, Acc);
options(["--manual-database" | Rest], Allowed, Acc) -> option(manual_database, true, Rest, Allowed, Acc);
options(["--manual-setup" | Rest], Allowed, Acc) -> option(manual_setup, true, Rest, Allowed, Acc);
options(["--with-delete" | Rest], Allowed, Acc) -> option(with_delete, true, Rest, Allowed, Acc);
options(["--method", Method | Rest], Allowed, Acc) -> option(method, Method, Rest, Allowed, Acc);
options(["--path", Path | Rest], Allowed, Acc) -> option(path, Path, Rest, Allowed, Acc);
options(["--search", Fields | Rest], Allowed, Acc) -> option(search, Fields, Rest, Allowed, Acc);
options(["--display", Field | Rest], Allowed, Acc) -> option(display, Field, Rest, Allowed, Acc);
options(["--port", Port | Rest], Allowed, Acc) ->
    case string:to_integer(Port) of
        {N, []} when N >= 0, N =< 65535 -> option(port, integer_to_list(N), Rest, Allowed, Acc);
        _ -> fail("--port must be an integer from 0 to 65535.")
    end;
options([Flag | _], _, _) -> fail(["Unknown option or missing value: ", Flag, ". Run zev help."]).

option(Key, Value, Rest, Allowed, Acc) ->
    case lists:member(Key, Allowed) andalso not maps:is_key(Key, Acc) of
        true -> options(Rest, Allowed, Acc#{Key => Value});
        false ->
            Flag = "--" ++ string:replace(atom_to_list(Key), "_", "-", all),
            fail(["Option ", Flag, " is repeated or not supported by this command. Run zev help."])
    end.

execute(help, _) ->
    io:put_chars("Ze'ev — plain Erlang web applications\n\n"
        "  zev new NAME [--tailwind] [--dry-run]       Create an OTP/rebar3 project\n"
        "      --minimal                            Start with one module and a shared layout\n"
        "      --supabase [--local-auth]             Create private todos with an explicit Supabase setup guide\n"
        "      --skills codex|claude|both|none       Defaults to both, or none with --minimal\n"
        "  zev skills install|update|remove         Manage project-local coding guidance\n"
        "      [--skills codex|claude|both] [--dry-run]\n"
        "                                           Install defaults to both; update/remove to installed tools\n"
        "  zev add tailwind [--dry-run]               Add optional standalone Tailwind CSS\n"
        "      [--preflight|--no-preflight]          Choose the browser reset without prompting\n"
        "  zev add sessions|data|html|live|channels|content|export [--dry-run]    Wire optional libraries into this app\n"
        "  zev generate blog NAME --path /PATH      Markdown collection, listing, and layouts\n"
        "  zev generate api NAME [--path /PATH]     JSON GET and POST handlers and tests\n"
        "  zev generate channel NAME [--path /PATH] Native WebSocket handler and tests\n"
        "      [--no-route] [--dry-run]             Both generators. Channel supports --manual-setup\n"
        "  zev generate live NAME [--path /PATH]   Live component, test, and optional GET route\n"
        "      [--dry-run] [--no-route] [--manual-setup]\n"
        "  zev generate page NAME [--path /PATH]     Page, template, EUnit test, GET route\n"
        "      [--template-only]                   Fixed template and data, without a page module\n"
        "      [--script] [--dry-run] [--no-route]   Add a browser module, preview, or register manually\n"
        "  zev generate route NAME --path /PATH     HTTP handler, test, and route\n"
        "      [--method GET|HEAD|POST|PUT|PATCH|DELETE|OPTIONS] [--no-route]\n"
        "  zev generate template NAME              Mustache template or partial\n"
        "  zev generate model NAME FIELD:TYPE...   Model with typed fields and tests\n"
        "      [--manual-setup]                     Add zev_store dependency and application yourself\n"
        "  zev generate resource NAME FIELD:TYPE... --path /PATH\n"
        "                                           Model, browser pages, templates, tests, routes\n"
        "      [--search FIELD[,FIELD...]] [--display FIELD] [--with-delete]\n"
        "      [--no-route]                         Print routes for manual wiring\n"
        "      [--manual-database]                  Preserve database modules/callbacks for manual wiring\n"
        "      [--manual-setup]                     Leave optional libraries and configuration to you\n"
        "  All generators accept --dry-run. Types: text, integer, boolean,\n"
        "      nullable_text, nullable_integer, nullable_boolean.\n"
        "  zev g page NAME                          Alias for generate page\n"
        "  zev server [--port PORT] [--no-reload]    Development server and Erlang shell\n"
        "      [--no-shell]                         Run without a terminal; Ctrl-C stops cleanly\n"
        "      [--no-browser-reload]                Watch files without refreshing browsers\n"
        "  zev console                              Same as server; use q(). to exit\n"
        "  zev routes                               List methods and paths, including static files\n"
        "  zev doctor                               Diagnose CLI, library, runtime, and tool versions\n"
        "  zev supabase setup [--dry-run]           Plan private-todo database and account setup\n"
        "                                           Reads .env with host environment precedence\n"
        "      --apply --project-ref REF            Deliberately apply SQL using the Supabase CLI\n"
        "      --sessions [--apply --offline]       Plan/install opt-in local durable sessions\n"
        "  zev upgrade [VERSION] [--dry-run]         Update Ze'ev dependencies together and test\n"
        "  zev registry [VERSION] [--dry-run]        Move an app from Git releases to package versions\n"
        "  zev test                                 rebar3 eunit\n"
        "  zev build                                rebar3 compile\n"
        "  zev release                              rebar3 as prod release\n"
        "  zev db status|setup|seed --offline        Preview or apply schema changes, or run a custom seed\n"
        "  zev db backup FOLDER --offline           Save a new recovery backup\n"
        "  zev db restore FOLDER --into NEW_DIR --offline\n"
        "                                           Restore into a new database folder\n"
        "      [--config FILE] [--release LAUNCHER]   Explicit config or packaged-app target\n"
        "Stop the target app before database commands. --offline acknowledges this requirement.\n\n"
        "Names use snake_case; pages may use paths such as members/show.\n"
        "Templates/assets refresh in place; code edits restart the app. Browsers refresh automatically.\n"),
    0;
execute(version, _) -> io:format("zev ~ts~n", [version()]), 0;
execute(doctor, Bundle) ->
    load_cli_module(Bundle, zev_cli_deps),
    load_cli_module(Bundle, zev_cli_doctor),
    zev_cli_doctor:run(Bundle);
execute({supabase_setup, Options}, Bundle) ->
    load_cli_module(Bundle, zev_cli_supabase_setup),
    supabase_setup_command(Options);
execute({upgrade, Options}, Bundle) ->
    Project = project(),
    load_cli_module(Bundle, zev_cli_deps),
    load_cli_module(Bundle, zev_cli_registry),
    load_cli_module(Bundle, zev_cli_upgrade),
    zev_cli_upgrade:run(Project, Options, fun rebar/3);
execute({registry, Options}, Bundle) ->
    Project = project(),
    [load_cli_module(Bundle, Module) || Module <-
        [zev_cli_deps, zev_cli_registry, zev_cli_upgrade, zev_cli_move]],
    zev_cli_move:run(Project, Bundle, Options, fun rebar/3);
execute({skills, Action, Options}, Bundle) ->
    #{build_root := Root} = project(),
    load_cli_module(Bundle, zev_cli_skills),
    Default = case Action of install -> both; _ -> installed end,
    zev_cli_skills:run(Bundle, Root, Action, maps:get(skills, Options, Default),
        maps:get(dry_run, Options, false));
execute({new, Name, Options}, Bundle) ->
    {ok, Cwd} = file:get_cwd(),
    Minimal = maps:get(minimal, Options, false),
    {Root, Base} = zev_cli_scaffold:new(Bundle, Cwd, Name, Minimal),
    Styled = case maps:get(tailwind, Options, false) of
        false -> Base;
        true -> load_cli_module(Bundle, zev_cli_tailwind), zev_cli_tailwind:new(Bundle, Base)
    end,
    Plan = case maps:get(supabase, Options, false) of
        false -> Styled;
        true ->
            load_cli_module(Bundle, zev_cli_deps),
            load_cli_module(Bundle, zev_cli_supabase),
            zev_cli_supabase:new(Bundle, Name, Options, Styled)
    end,
    load_cli_module(Bundle, zev_cli_skills),
    DefaultSkills = case Minimal of true -> none; false -> both end,
    Skills = zev_cli_skills:new(Bundle, maps:get(skills, Options, DefaultSkills)),
    zev_cli_files:apply(Root, Plan ++ Skills, new, maps:get(dry_run, Options, false)),
    case maps:get(supabase, Options, false) of
        false -> io:format("~nNext: cd ~s && zev server~n", [Name]);
        true -> io:format("~nNext: cd ~s and follow docs/supabase.md to configure your provider and accounts.\n", [Name])
    end,
    0;
execute({add_tailwind, Options}, Bundle) ->
    #{root := Root, build_root := BuildRoot} = project(),
    load_cli_module(Bundle, zev_cli_tailwind),
    Preflight = tailwind_preflight(Options),
    io:format("Tailwind Preflight: ~s.~n", [case Preflight of true -> "enabled"; false -> "disabled" end]),
    Plan = zev_cli_tailwind:add(Bundle, Root, BuildRoot, Preflight),
    zev_cli_files:apply(BuildRoot, Plan, existing, maps:get(dry_run, Options, false)),
    io:put_chars("Tailwind setup: edit assets/tailwind.css and templates, then run zev server.\n"),
    0;
execute({add_optional, Library, Options}, Bundle) ->
    #{root := Root} = Project = project(),
    load_cli_module(Bundle, zev_cli_deps),
    load_cli_module(Bundle, zev_cli_optional),
    {Plan, Next} = zev_cli_optional:plan(Project, [Library], []),
    zev_cli_files:apply(Root, Plan, existing, maps:get(dry_run, Options, false)),
    io:put_chars(Next),
    optional_instructions(Library),
    0;
execute({page, Name, Options}, Bundle) ->
    #{root := Root, app := App} = project(),
    {Plan, Route} = zev_cli_scaffold:page(Bundle, Root, App, Name, Options),
    zev_cli_files:apply(Root, Plan, existing, maps:get(dry_run, Options, false)),
    case maps:get(no_route, Options, false) of
        true -> io:format("~nAdd to ~s:routes/0 when ready:~n    ~s~n", [App, Route]);
        false -> ok
    end,
    0;
execute({generate, Kind, Name, Options}, Bundle) ->
    #{root := Root, build_root := BuildRoot, app := App} = project(),
    load_cli_module(Bundle, zev_cli_generate),
    case Kind of
        K when K =:= "resource"; K =:= "model"; K =:= "live"; K =:= "channel"; K =:= "blog" ->
            case Root =:= BuildRoot orelse maps:get(manual_setup, Options, false) of
                true -> ok;
                false -> fail("Automatic generator setup needs an independent app build root. Model, resource, channel and live generators support --manual-setup for shared builds.")
            end,
            load_cli_module(Bundle, zev_cli_deps),
            load_cli_module(Bundle, zev_cli_optional);
        _ -> ok
    end,
    {Plan, Instructions} = zev_cli_generate:plan(Kind, Bundle, Root, App, Name, Options),
    zev_cli_files:apply(Root, Plan, existing, maps:get(dry_run, Options, false)),
    io:format("~ts", [Instructions]),
    0;
execute({server, #{no_shell := true} = Options}, _) ->
    server_no_shell(Options);
execute({server, Options}, _) ->
    #{build_root := Root, root := Source, app := App} = project(),
    Env = case maps:find(port, Options) of {ok, P} -> [{"PORT", P}]; error -> [] end,
    %% rebar starts --apps before evaluating --eval, including when the
    %% project's shell config names the user app. Start only zev there so the
    %% development permission is set before the user application's callback.
    {Watch, Failure} = case maps:get(no_reload, Options, false) of
        %% Keep startup failures inspectable in the shell, as rebar --apps does.
        true -> {"", io_lib:format(
            "io:format(\"Failed to start ~~s: ~~tp~~n\", [~tp, Reason])", [App])};
        false ->
            %% Erlang term formatting quotes paths safely; no shell interpolation.
            {io_lib:format(", {ok, _} = zev_dev:start(~s, ~tp, ~tp)",
                [App, Root, dev_options(Source, Options)]), "erlang:error(Reason)"}
    end,
    %% Format the marker at runtime so rebar's echoed expression cannot match it.
    Eval = io_lib:format("ok = application:set_env(zev, development_server, true), "
        "case application:ensure_all_started(~s) of "
        "{ok, _} -> io:format(\"Ze'ev app ~~s started.~~n\", [~tp])~s; "
        "{error, Reason} -> ~s end.", [App, App, Watch, Failure]),
    Args = ["shell", "--apps", "zev", "--eval", lists:flatten(Eval)],
    io:put_chars("Starting the app with rebar3 shell. Exit with q().\n"),
    rebar(Root, Args, Env);
execute({rebar, Args}, _) ->
    #{build_root := Root} = project(),
    rebar(Root, Args, []);
execute(routes, _) -> routes_command();
execute({db, Action, Options}, _) -> database_command(Action, Options).

optional_instructions(content) ->
    io:put_chars("Content packages are configured. Run bin/zev build, then zev generate blog posts --path /journal.\n");
optional_instructions(export) ->
    io:put_chars("Export package is configured. Run bin/zev build, then use zev:export/3 to export selected public pages.\n");
optional_instructions(sessions) ->
    io:put_chars("Sessions setup: run bin/zev build, then add [zev:browser()] to both form routes.\n"
        "Review sessions.origin in config/0; production needs your explicit HTTPS origin.\n"
        "In existing public route tests, use zev:compile(App, #{port => 0, sessions => false}).\n"
        "For browser/session tests, use zev_test:with_app/3.\n");
optional_instructions(data) ->
    io:put_chars("SQLite is installed. Run bin/zev build, then generate a resource or declare database/0.\n"
        "Stop the app. Preview changes with bin/zev db status --offline.\n"
        "Apply them with bin/zev db setup --offline. Set ZEV_DATABASE to the same absolute file path for release setup and startup.\n");
optional_instructions(channels) ->
    io:put_chars("Run bin/zev build, then bin/zev g channel updates. Configure verification before allowing joins.\n");
optional_instructions(live) ->
    io:put_chars("Generate a component with bin/zev g live greeting. Add --path /greeting to try it on its own route.\n"
        "Review sessions.origin in config/0. Production needs your explicit HTTPS origin.\n"
        "In existing public route tests, use zev:compile(App, #{port => 0, sessions => false}).\n"
        "For browser/session tests, use zev_test:with_app/3.\n");
optional_instructions(html) ->
    io:put_chars("HTML setup: run bin/zev build, then include zev_html/include/zev_html.hrl in modules\n"
        "that use HTML element macros. See the HTML guide for a complete example.\n").

%% The launcher VM becomes the server: no detached or nested server process.
server_no_shell(Options) ->
    #{build_root := Root, root := Source, app := Name} = project(),
    case rebar(Root, ["compile"], []) of
        0 ->
            ok = file:set_cwd(Root),
            case maps:find(port, Options) of {ok, Port} -> true = os:putenv("PORT", Port); error -> ok end,
            code:add_paths(project_paths(Root)),
            App = list_to_atom(Name),
            try
                server_config(),
                ok = application:set_env(zev, development_server, true, [{persistent, true}]),
                case application:ensure_all_started(App) of
                    {ok, _} -> ok;
                    %% OTP adds the application callback around its original
                    %% startup failure. Keep that reason instead of a badmatch.
                    {error, {_FailedApp, {Inner, {zev_application, start, _Args}}}} ->
                        exit(Inner);
                    {error, StartError} -> exit(StartError)
                end,
                %% Keep a port selected by the OS stable across code reloads.
                case {os:getenv("PORT"), application:get_key(App, mod)} of
                    {"0", {ok, {zev_application, Module}}} ->
                        {_, ChosenPort} = zev_cowboy:addr({zev, Module}),
                        true = os:putenv("PORT", integer_to_list(ChosenPort));
                    _ -> ok
                end,
                case maps:get(no_reload, Options, false) of
                    true -> ok;
                    false ->
                        {ok, _} = zev_dev:start(App, Root, dev_options(Source, Options))
                end,
                io:put_chars("Ze'ev server: press Ctrl-C to stop (SIGTERM also stops cleanly).\n"),
                receive after infinity -> ok end
            catch
                Class:Reason:Stack ->
                    print_framework_error(Class, Reason, Stack),
                    init:stop(1),
                    receive after infinity -> ok end
            end;
        Status -> Status
    end.

%% Read the same development configuration used by the documented database and
%% session setup. Persistent values survive loading .app files and code reloads.
server_config() ->
    {ok, Terms} = file:consult("rebar.config"),
    Config = case filelib:is_regular("rebar.config.script") of
        true ->
            {ok, Evaluated} = file:script("rebar.config.script",
                [{'CONFIG', Terms}, {'SCRIPT', "rebar.config.script"}]),
            Evaluated;
        false -> Terms
    end,
    Shell = proplists:get_value(shell, Config, []),
    Relx = proplists:get_value(relx, Config, []),
    case proplists:get_value(config, Shell, proplists:get_value(sys_config, Relx)) of
        undefined ->
            case proplists:is_defined(sys_config_src, Relx) of
                false -> ok;
                true -> fail("--no-shell needs a plain sys.config file in shell.config; sys_config_src is not supported.")
            end;
        Path ->
            {ok, [Environment]} = file:consult(Path),
            case lists:any(fun is_list/1, Environment) of
                false -> ok;
                true -> fail("--no-shell needs a plain sys.config application-environment list; expand included config files first.")
            end,
            application:set_env(Environment, [{persistent, true}])
    end.

dev_options(Source, Options) ->
    #{source_dir => Source, browser_reload => not maps:get(no_browser_reload, Options, false)}.

project_paths(Root) ->
    lists:usort(filelib:wildcard(filename:join(Root, "_build/default/lib/*/ebin")) ++
        filelib:wildcard(filename:join(Root, "_build/default/lib/*/apps/*/ebin"))).

%% Explicit choices never read stdin. Pipes and redirected output keep the
%% existing-app default, so automated commands cannot wait for an answer.
tailwind_preflight(Options) ->
    case maps:find(preflight, Options) of
        {ok, Choice} -> Choice;
        error ->
            case io:getopts() of
                Opts when is_list(Opts) ->
                    case proplists:get_value(stdin, Opts, false) andalso
                            proplists:get_value(stdout, Opts, false) of
                        true -> ask_preflight();
                        false -> false
                    end;
                _ -> false
            end
    end.

ask_preflight() ->
    case io:get_line("Enable Tailwind Preflight? It resets browser styles and may change "
            "existing headings, lists, forms, and spacing. [y/N] ") of
        eof -> false;
        {error, _} -> fail("Cannot read the Preflight choice. Use --preflight or --no-preflight.");
        Line ->
            case string:lowercase(string:trim(Line)) of
                "y" -> true;
                "yes" -> true;
                "" -> false;
                "n" -> false;
                "no" -> false;
                _ -> io:put_chars("Please enter y or n.\n"), ask_preflight()
            end
    end.

routes_command() ->
    #{build_root := Root, app := App} = project(),
    case rebar(Root, ["compile"], []) of
        0 ->
            case os:find_executable("erl") of
                false -> fail("erl is required on PATH.");
                Erl ->
                    %% Git packages keep their compiled code inside
                    %% apps/PACKAGE; shared-checkout apps use the direct ebin.
                    Paths = project_paths(Root),
                    Eval = lists:flatten(io_lib:format("halt(zev_cli:print_routes(~s)).", [App])),
                    Port = open_port({spawn_executable, Erl}, [binary, exit_status,
                        use_stdio, stderr_to_stdout, {cd, Root},
                        {args, ["-noshell", "-pa"] ++ Paths ++ ["-eval", Eval]}]),
                    command_output(Port)
            end;
        Status -> Status
    end.

%% Runs in a fresh VM containing the project's compiled code, not the launcher.
print_routes(Module) ->
    try
        {module, zev} = code:ensure_loaded(zev),
        case erlang:function_exported(zev, routes, 1) of
            true -> ok;
            false -> fail("Route listing needs a newer Ze'ev library. Update the app's dependencies together.")
        end,
        Routes = zev:routes(Module),
        io:format("~-8s ~s~n", ["METHOD", "PATH"]),
        lists:foreach(fun(#{method := Method, path := Path}) ->
            io:format("~-8s ~ts~n", [Method, path_text(Path)])
        end, Routes),
        io:put_chars("HEAD falls back to GET; OPTIONS is automatic unless declared.\n"),
        0
    catch
        throw:{cli_error, Message} -> io:format(standard_error, "zev: ~ts~n", [Message]), 1;
        Class:Reason:Stack -> print_framework_error(Class, Reason, Stack)
    end.

print_framework_error(Class, Reason, Stack) ->
    case code:ensure_loaded(zev_errors) of
        {module, zev_errors} ->
            io:format(standard_error, "~ts~n", [zev_errors:format({Class, Reason, Stack})]);
        _ ->
            %% A partially upgraded application can still explain the version
            %% mismatch without crashing the project-selected CLI itself.
            io:format(standard_error, "zev: ~tp~n", [Reason])
    end,
    1.

path_text(Path) ->
    case unicode:characters_to_list(Path) of
        Text when is_list(Text) -> Text;
        _ ->
            %% The router accepts byte binaries, including non-UTF-8 segments.
            %% Percent-escape those bytes so terminal output remains readable.
            [case Byte < 128 of
                true -> Byte;
                false -> io_lib:format("%~2.16.0B", [Byte])
            end || Byte <- binary_to_list(Path)]
    end.

%% Older project launchers bootstrap only the original three CLI modules. Load
%% optional command helpers from the selected CLI bundle, without building the app.
load_cli_module(Bundle, Module) ->
    case code:is_loaded(Module) of
        false ->
            Source = filename:join(Bundle, "src/" ++ atom_to_list(Module) ++ ".erl"),
            case compile:file(Source, [binary, report_errors, report_warnings, warnings_as_errors]) of
                {ok, Module, Beam} ->
                    {module, Module} = code:load_binary(Module, Source, Beam), ok;
                _ -> fail("Cannot compile the CLI command helper.")
            end;
        _ -> ok
    end.

supabase_setup_command(Options) ->
    #{build_root := Root, root := Source, app := App} = project(),
    case rebar(Root, ["compile"], []) of
        0 ->
            code:add_paths(project_paths(Root)),
            case maps:get(sessions, Options, false) of
                true -> zev_cli_supabase_setup:run_sessions(Source, App, Options);
                false -> zev_cli_supabase_setup:run(Source, Options)
            end;
        Status -> Status
    end.

database_command(Action, Options) ->
    case maps:get(offline, Options, false) of
        true -> ok;
        false -> fail("Stop the target app, then add --offline. Database commands must not open a database used by another Erlang process.")
    end,
    Paths = maps:map(fun(_, Path) -> filename:absname(Path) end,
        maps:with([backup, into, config, release], Options)),
    Operation = maps:with([backup, into], Paths),
    case maps:find(release, Paths) of
        error -> development_database(Action, Operation, Paths);
        {ok, Launcher} -> release_database(Action, Operation, Paths, Launcher)
    end.

development_database(Action, Operation, Paths) ->
    #{build_root := Root, app := App} = project(),
    Eval = lists:flatten(io_lib:format("zev_db:cli(~s, ~p, ~tp).", [App, Action, Operation])),
    ConfigArgs = case maps:find(config, Paths) of {ok, C} -> ["--config", C]; error -> [] end,
    io:format("Database target: development app ~s in ~ts (app must be stopped).~n", [App, Root]),
    %% Load the shell's config and app code, but start no app-owned workers.
    %% Keep stdin open until the eval exits, including in CI; an inherited EOF
    %% can close rebar's shell before eval runs.
    Port = open_port({spawn_executable, rebar_executable()}, [binary, exit_status,
        use_stdio, stderr_to_stdout, {cd, Root},
        {args, ["shell", "--apps", "zev", "--eval", Eval] ++ ConfigArgs}]),
    command_output(Port).

release_database(Action, Operation, Paths, Launcher) ->
    App = filename:basename(Launcher),
    zev_cli_scaffold:existing_app_name(App),
    case filelib:is_regular(Launcher) of true -> ok; false -> fail("Cannot find the release launcher.") end,
    Env = case maps:find(config, Paths) of {ok, C} -> [{"RELX_CONFIG_PATH", C}]; error -> [] end,
    io:format("Database target: packaged app ~s via ~ts (app must be stopped).~n", [App, Launcher]),
    %% The launcher supplies the release's actual VM identity and config.
    %% console_clean does not start the app or its database workers.
    Eval = io_lib:format("code:add_paths(filelib:wildcard(\"lib/*/ebin\")), case code:ensure_loaded(zev_db) of {module, zev_db} -> zev_db:cli(~s, ~p, ~tp); _ -> io:put_chars(\"This release needs a newer Ze'ev library for database commands.\\n\"), halt(1) end.~n",
        [App, Action, Operation]),
    Port = open_port({spawn_executable, Launcher},
        [binary, exit_status, use_stdio, stderr_to_stdout, {args, ["console_clean"]}, {env, Env}]),
    true = port_command(Port, unicode:characters_to_binary(Eval)),
    command_output(Port).

command_output(Port) ->
    receive
        {Port, {data, Data}} -> io:put_chars(Data), command_output(Port);
        {Port, {exit_status, Status}} -> Status
    end.

project() ->
    {ok, Cwd} = file:get_cwd(),
    project(Cwd).

%% Resolve from an explicit directory so discovery can be tested without changing
%% the VM's working directory. Generation and building have separate roots.
project(Directory) ->
    case zev_cli_files:project_root(normalize_path(Directory)) of
        none -> fail("No .zev project found. Create one with zev new NAME.");
        Dir -> project_config(Dir, zev_cli_files:read(filename:join(Dir, ".zev")))
    end.

project_config(Dir, Data) ->
    Lines = [string:trim(Line) || Line <- string:split(binary_to_list(Data), "\n", all),
        string:trim(Line) =/= ""],
    {App, BuildRoot} = case Lines of
        [Name] -> {Name, Dir};
        [Name, "build_root=" ++ Relative] when Relative =/= "" ->
            case filename:pathtype(Relative) of
                relative -> {Name, normalize_path(filename:join(Dir, Relative))};
                _ -> fail(".zev build_root must be a path relative to the app folder.")
            end;
        _ -> fail(".zev must contain the app name, optionally followed by build_root=../.. on a second line.")
    end,
    zev_cli_scaffold:existing_app_name(App),
    Root = normalize_path(Dir),
    case lists:prefix(filename:split(BuildRoot), filename:split(Root)) of
        true -> ok;
        false -> fail("A shared build_root must be an ancestor of the app folder.")
    end,
    case filelib:is_regular(filename:join(BuildRoot, "rebar.config")) of
        true -> ok;
        false -> fail("Cannot find rebar.config in the .zev build_root (or app folder).")
    end,
    #{root => Root, app => App, build_root => BuildRoot}.

normalize_path(Path) ->
    filename:join(lists:reverse(lists:foldl(fun
        (".", Acc) -> Acc;
        ("..", ["/"]) -> ["/"];
        ("..", [_ | Rest]) -> Rest;
        (Part, Acc) -> [Part | Acc]
    end, [], filename:split(filename:absname(Path))))).

rebar(Root, Args, Env) ->
    %% Preserve the real terminal for the Erlang shell. No shell string interpolation.
    Port = open_port({spawn_executable, rebar_executable()},
        [exit_status, nouse_stdio, {args, Args}, {cd, Root}, {env, Env}]),
    receive {Port, {exit_status, Status}} -> Status end.

rebar_executable() ->
    case os:find_executable("rebar3") of
        false -> fail("rebar3 is required on PATH.");
        Exe -> Exe
    end.

fail(Message) -> throw({cli_error, Message}).
