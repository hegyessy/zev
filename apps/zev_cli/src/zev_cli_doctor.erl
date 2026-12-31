%% Diagnostics never fetch dependencies, compile application code, or repair tools.
%% rebar.config.script is evaluated as trusted project code, as rebar3 does.
-module(zev_cli_doctor).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([run/1]).
-ifdef(TEST).
-export([inspect/2, tailwind/1, package/1, status/1, redact/1, platform/0, git_check/3,
    release_config/2]).
-endif.

run(Bundle) ->
    {ok, Cwd} = file:get_cwd(),
    Rows = inspect(filename:absname(Bundle), project(Cwd)),
    lists:foreach(fun({State, Label, Detail}) ->
        io:format("~s ~-24ts ~ts~n", [mark(State), Label, Detail])
    end, Rows),
    io:put_chars("Doctor does not fetch, repair, compile application code, or start the app.\n"),
    status(Rows).

status(Rows) -> case lists:keymember(error, 1, Rows) of true -> 1; false -> 0 end.
mark(ok) -> "OK";
mark(info) -> "--";
mark(warning) -> "WARN";
mark(error) -> "FAIL".

inspect(Bundle, Root) ->
    Global = global_bundle(Bundle),
    GlobalRows = case Global of
        none -> [{info, "Ze'ev CLI (global)", "not found on PATH"}];
        _ -> cli("Ze'ev CLI (global)", Global)
    end,
    Reported = zev_cli:version(),
    Runtime = [{case Reported =:= version(Bundle) of true -> ok; false -> error end,
        "CLI running doctor", [Reported, " (--version); package metadata ", version(Bundle), "  ", Bundle]}],
    OTP = erlang:system_info(otp_release),
    OTPRow = {case string:to_integer(OTP) of {N, _} when N >= 28 -> ok; _ -> error end,
        "Erlang/OTP", [OTP, " (requires >= 28)  ", code:root_dir()]},
    Base = GlobalRows ++ Runtime ++ [OTPRow, tool("rebar3", true)],
    case Root of
        none -> Base ++ [{info, "Project", "outside a Ze'ev project"},
            {info, "Tailwind compiler", "unused outside a project"},
            {info, "Deno", "unused outside a project"}] ++ git([repository()], Bundle);
        _ -> Base ++ project_rows(Bundle, Global, Root)
    end.

project_rows(Bundle, Global, Root) ->
    try zev_cli:project(Root) of
        #{build_root := BuildRoot} ->
            BuildRows = case BuildRoot =:= Root of
                true -> []; false -> [{info, "Build root", BuildRoot}] end,
            [{info, "Project", Root}] ++ BuildRows ++ project_rows(Bundle, Global, Root, BuildRoot)
    catch
        throw:{cli_error, Message} -> [{info, "Project", Root}, {error, "Project configuration", Message}]
    end.

project_rows(Bundle, Global, Root, BuildRoot) ->
    ProjectCLI = project_cli(BuildRoot),
    Prefix = cli("Ze'ev CLI (project)", ProjectCLI),
    Script = case filelib:is_regular(filename:join(BuildRoot, "rebar.config.script")) of
        true -> [{info, "Configuration", "evaluating rebar.config.script as trusted project code"}];
        false -> []
    end,
    case zev_cli_deps:read_config(BuildRoot) of
        {error, _} -> Prefix ++ Script ++ [{error, "Configuration",
            "cannot read rebar.config or evaluate trusted rebar.config.script; check the configuration separately"}];
        {ok, Config} ->
            Deps = framework(proplists:get_value(deps, Config, [])),
            {LockRows, Locks} = locks(BuildRoot),
            Names = lists:usort([N || {N, _, _} <- application:loaded_applications(), zev_cli_deps:is_zev(N)] ++
                [binary_to_atom(N) || {N, _, _} <- Locks, is_binary(N), zev_name(N)]),
            AllDeps = Deps ++ [{N, undeclared} || N <- Names, not lists:keymember(N, 1, Deps)],
            Libraries = [library(BuildRoot, D, Locks) || D <- AllDeps],
            %% A Ze'ev-named package from another repository has its own releases.
            Tags = lists:usort([tag(S) || {_, S} <- Deps, tag(S) =/= "unversioned", not separate(S)]),
            Mismatch = case Tags of
                [_] -> [];
                [] -> [];
                _ -> [{error, "Library releases", ["mismatched declared releases; ", upgrade_hint(Deps)]}]
            end,
            URLs = lists:usort([U || {_, S} <- Deps, U <- [url(S)], U =/= none]),
            Prefix ++ Script ++ LockRows ++ Libraries ++ Mismatch ++ release_config(BuildRoot, Config) ++
                advice(Global, Bundle, Deps) ++ [tailwind(Root),
                    tool("deno", deno_used(BuildRoot) orelse deno_used(Root))] ++
                git(URLs, BuildRoot)
    end.

%% Inspect literal files only. In particular, sys_config_src templates and
%% profile selection belong to rebar3/relx, not to this read-only diagnosis.
release_config(Root, Config) ->
    Shell = config_file(Root, option(config, option(shell, Config, []), absent)),
    Relx = option(relx, Config, []),
    Source = option(sys_config_src, Relx, absent),
    Release = case Source =/= absent andalso Source =/= false of
        true -> source;
        false -> case option(sys_config, Relx, absent) of
            absent -> default_release_config(Root, Source);
            Path -> config_file(Root, Path)
        end
    end,
    Deps = framework(option(deps, Config, [])),
    Mnesia = lists:keymember(zev_session_mnesia, 1, Deps) orelse
        has_mnesia(Shell) orelse has_mnesia(Release),
    SQLite = [{info, "Release storage",
        "Generated SQLite stores read ZEV_DATABASE. Use the same absolute path for setup and the running release."}
        || lists:keymember(zev_sqlite, 1, Deps)],
    SQLite ++ case Mnesia of
        false -> [];
        true ->
            Profiles = lists:filtermap(fun
                ({Name, Options}) when is_atom(Name) ->
                    case release_selection(option(relx, Options, [])) of
                        true -> {true, atom_to_list(Name)};
                        false -> false
                    end;
                (_) -> false
            end, list(option(profiles, Config, []))),
            Limits = [{warning, "Release configuration", ["profile ", Name,
                " overrides release config selection; that profile's packaged configuration is not verified"]}
                || Name <- Profiles] ++ [{warning, "Release configuration",
                    "per-release config selection present; packaged configuration is not verified"}
                    || embedded_release_selection(Relx)] ++ [{warning, "Release configuration",
                    "external relx.config selected; packaged configuration is not verified"}
                    || Relx =:= [], filelib:is_regular(filename:join(Root, "relx.config"))],
            config_file_rows("Shell configuration", Shell) ++ case Limits of
                [] -> config_file_rows("Release configuration", Release) ++
                    release_relationship(Shell, Release) ++ storage_rows(Release);
                _ -> Limits
            end
    end.

option(Key, Options, Default) when is_list(Options) -> proplists:get_value(Key, Options, Default);
option(_, _, Default) -> Default.
list(Value) when is_list(Value) -> Value;
list(_) -> [].

release_selection(Options) -> option(sys_config, Options, absent) =/= absent orelse
    option(sys_config_src, Options, absent) =/= absent orelse embedded_release_selection(Options).
embedded_release_selection(Options) -> lists:any(fun
    (Release) when is_tuple(Release), tuple_size(Release) >= 4, tuple_size(Release) =< 5,
            element(1, Release) =:= release ->
        release_selection(element(tuple_size(Release), Release));
    (_) -> false
end, list(Options)).

default_release_config(Root, Source) ->
    case Source =:= absent andalso filelib:is_regular(filename:join(Root, "config/sys.config.src")) of
        true -> source;
        false -> case file:read_file_info(filename:join(Root, "config/sys.config")) of
            {error, enoent} -> absent;
            _ -> config_file(Root, "config/sys.config")
        end
    end.

config_file(_, absent) -> absent;
config_file(_, false) -> disabled;
config_file(Root, Path) when is_list(Path), Path =/= [] ->
    case lists:all(fun(C) -> is_integer(C) andalso C > 0 end, Path) of
        false -> unknown;
        true ->
            case file:consult(filename:absname(Path, Root)) of
                {ok, [Settings]} when is_list(Settings) ->
                    case lists:any(fun is_list/1, Settings) of
                        true -> includes;
                        false -> case lists:all(fun
                            ({App, Values}) when is_atom(App), is_list(Values) ->
                                lists:all(fun({Key, _}) when is_atom(Key) -> true; (_) -> false end, Values);
                            (_) -> false
                        end, Settings) of
                            true -> {plain, filename:absname(Path, Root), Settings};
                            false -> invalid
                        end
                    end;
                {error, enoent} -> missing;
                {error, Reason} when is_atom(Reason) -> unreadable;
                _ -> invalid
            end
    end;
config_file(_, _) -> unknown.

has_mnesia({plain, _, Settings}) -> lists:keymember(mnesia, 1, Settings);
has_mnesia(_) -> false.

config_file_rows(Label, missing) -> [{error, Label, "named plain config file is missing"}];
config_file_rows(Label, unreadable) -> [{error, Label, "named plain config file cannot be read"}];
config_file_rows(Label, invalid) -> [{error, Label, "named plain config file is not a valid application configuration"}];
config_file_rows(Label, unknown) -> [{warning, Label, "config choice is not a single plain filename; inspect it separately"}];
config_file_rows(Label, disabled) -> [{info, Label, "plain config selection is explicitly disabled"}];
config_file_rows(Label, source) -> [{warning, Label, "sys_config_src selected; expanded release configuration is not inspected"}];
config_file_rows(Label, includes) -> [{warning, Label, "config includes other files; combined configuration is not inspected"}];
config_file_rows(_, _) -> [].

release_relationship({plain, _, _}, absent) ->
    [{warning, "Release configuration", "shell config is not selected for the release; release may use different settings"}];
release_relationship({plain, Shell, _}, {plain, Release, _}) when Shell =/= Release ->
    [{warning, "Release configuration", "shell and release select different files; confirm the intended settings"}];
release_relationship({plain, Same, _}, {plain, Same, _}) ->
    [{info, "Release configuration", "shell and base release select the same plain file; deployment readiness is not checked"}];
release_relationship(absent, absent) ->
    [{warning, "Release configuration", "no plain shell or release config selected; confirm Mnesia storage configuration"}];
release_relationship(_, _) -> [].

storage_rows({plain, _, Settings}) ->
    Values = option(mnesia, Settings, []),
    case option(dir, Values, absent) of
        absent -> [{warning, "Release storage", "no explicit Mnesia directory in the plain release config; runtime default depends on node and working directory"}];
        Dir ->
            try filename:pathtype(Dir) of
                absolute -> [{info, "Release storage",
                    "absolute Mnesia directory configured; existence, permissions, and database initialization are not checked"}];
                _ -> [{warning, "Release storage",
                    "relative Mnesia directory depends on the release working directory; choose deployment storage explicitly"}]
            catch error:_ -> [{error, "Release storage", "Mnesia directory is not a valid filename"}]
            end
    end;
storage_rows(_) -> [].

project(Dir) ->
    case filelib:is_file(filename:join(Dir, ".zev")) of
        true -> Dir;
        false -> case filename:dirname(Dir) of Dir -> none; Parent -> project(Parent) end
    end.

project_cli(Root) ->
    Checkout = filename:join(Root, "apps/zev_cli"),
    case filelib:is_regular(filename:join(Checkout, "src/zev_cli.app.src")) of
        true -> Checkout;
        false ->
            Installed = filename:join(Root, "_build/default/lib/zev_cli"),
            case filelib:is_regular(filename:join(Installed, "src/zev_cli.app.src")) of
                true -> Installed;
                false -> filename:join(Installed, "apps/zev_cli")
            end
    end.

global_bundle(Bundle) ->
    case os:getenv("ZEV_DOCTOR_GLOBAL_BUNDLE") of
        false -> case os:find_executable("zev") of
            false -> case filelib:is_regular(filename:join(Bundle, "bin/zev.escript")) of
                true -> Bundle; false -> none end;
            Exe ->
                Candidate = filename:dirname(filename:dirname(resolve(Exe, 16))),
                case filelib:is_regular(filename:join(Candidate, "src/zev_cli.app.src")) of
                    true -> Candidate; false -> none
                end
        end;
        Path -> Path
    end.
resolve(Path, 0) -> Path;
resolve(Path, N) -> case file:read_link(Path) of
    {ok, Target} -> resolve(filename:absname(Target, filename:dirname(Path)), N - 1);
    _ -> Path
end.

cli(Label, Path) ->
    case version(Path) of
        "unavailable" -> [{error, Label, ["unavailable  ", Path,
            "; dependency cache may be cold; run rebar3 get-deps separately"]}];
        Version -> [{ok, Label, [Version, "  ", Path]}, package_row(Path)]
    end.
version(Path) ->
    case file:consult(filename:join(Path, "src/zev_cli.app.src")) of
        {ok, [{application, zev_cli, Props}]} -> proplists:get_value(vsn, Props, "unavailable");
        _ -> "unavailable"
    end.
package_row(Path) ->
    case package(Path) of
        {ok, Revision} -> {ok, "CLI provenance", [Revision, "; packaged source checksums match"]};
        unverified -> {info, "CLI provenance", "unverified (source checkout or older package has no source stamp)"};
        {error, Message} -> {error, "CLI provenance", Message}
    end.
package(Path) ->
    case file:consult(filename:join(Path, "source-stamp.term")) of
        {error, enoent} -> unverified;
        {ok, [#{revision := Revision, files := Files}]} when is_list(Files) ->
            try
                Expected = lists:sort([Name || {Name, _} <- Files]),
                Actual = lists:sort([filename:basename(P) || P <- filelib:wildcard(filename:join(Path, "src/*")),
                    filelib:is_regular(P)]),
                true = Expected =:= Actual,
                true = lists:all(fun({Name, SHA}) ->
                    true = filename:basename(Name) =:= Name,
                    {ok, Data} = file:read_file(filename:join([Path, "src", Name])),
                    crypto:hash(sha256, Data) =:= SHA
                end, Files),
                {ok, Revision}
            catch _:_ -> {error, "packaged source differs from its stamp; reinstall the global CLI"} end;
        _ -> {error, "cannot read package source stamp; reinstall the global CLI"}
    end.

framework(Deps) -> [D || Term <- Deps, D <- [dependency(Term)],
    D =/= none, zev_cli_deps:is_zev(element(1, D))].
dependency({Name, _, Source}) -> {Name, Source};
dependency({Name, Source}) -> {Name, Source};
dependency(Name) when is_atom(Name) -> {Name, unversioned};
dependency(_) -> none.
zev_name(<<"zev">>) -> true;
zev_name(<<"zev_", _/binary>>) -> true;
zev_name(_) -> false.
tag({git_subdir, _, {tag, T}, _}) -> T;
tag({git, _, {tag, T}}) -> T;
tag({git_subdir, _, {ref, T}, _}) -> "ref:" ++ T;
tag({git, _, {ref, T}}) -> "ref:" ++ T;
tag(S) when is_list(S) -> S;
tag(undeclared) -> "not declared (transitive or loaded)";
tag(_) -> "unversioned".
url({git_subdir, U, _, _}) -> U;
url({git, U, _}) -> U;
url(_) -> none.
separate({git, _, _}) -> true;
separate(_) -> false.
locks(Root) ->
    case file:consult(filename:join(Root, "rebar.lock")) of
        {error, enoent} -> {[{info, "Dependency lock", "absent; declarations have not been resolved"}], []};
        {ok, [{_, Entries} | _]} when is_list(Entries) -> {[], Entries};
        _ -> {[{error, "Dependency lock", "cannot read rebar.lock"}], []}
    end.
lock(Name, Locks) ->
    case lists:keyfind(atom_to_binary(Name), 1, Locks) of
        {_, {git_subdir, _, Ref, _}, _} -> format(Ref);
        {_, {git, _, Ref}, _} -> format(Ref);
        {_, {pkg, _, V}, _} -> binary_to_list(V);
        false -> "absent";
        _ -> "unrecognized"
    end.
format({ref, R}) -> R;
format({tag, T}) -> T;
format(T) -> lists:flatten(io_lib:format("~tp", [T])).
library(Root, {Name, Source}, Locks) ->
    N = atom_to_list(Name),
    Candidates = [filename:join([Root, "apps", N, "src", N ++ ".app.src"]),
        filename:join([Root, "_build/default/lib", N, "apps", N, "src", N ++ ".app.src"]),
        filename:join([Root, "_build/default/lib", N, "ebin", N ++ ".app"])],
    {Available, Actual} = case [{P, V} || P <- Candidates, V <- [app_version(P, Name)], V =/= none] of
        [{P, V} | _] -> {[V, " (", P, ")"], V};
        [] -> {"unavailable (cold cache)", none}
    end,
    Loaded = case application:get_key(Name, vsn) of {ok, Vsn} -> Vsn; _ -> "not loaded" end,
    State = case {semver(tag(Source)), semver(Actual)} of
        {{ok, Expected}, {ok, Present}} ->
            case satisfies(Source, Expected, Present) of true -> ok; false -> error end;
        _ -> ok
    end,
    {State, "Library " ++ N, ["declared ", tag(Source), "; locked ", lock(Name, Locks),
        "; available ", Available, "; loaded in doctor VM ", Loaded]}.
satisfies("~> " ++ _, {Major, Minor, _, _} = Oldest, {Major, Minor, _, _} = Present) ->
    zev_cli_deps:compare(Present, Oldest) =/= lt;
satisfies(_, Expected, Present) -> Expected =:= Present.
app_version(Path, Name) -> case file:consult(Path) of
    {ok, [{application, Name, Props}]} -> proplists:get_value(vsn, Props, none);
    _ -> none
end.
advice(Global, Bundle, Deps) ->
    V = version(case Global of none -> Bundle; _ -> Global end),
    case lists:keyfind(zev_cli, 1, Deps) of
        {_, S} -> case {semver(V), semver(tag(S))} of
            {{ok, A}, {ok, B}} -> case zev_cli_deps:compare(A, B) of
                gt -> [{warning, "Upgrade advice", ["global CLI is newer than this project's pin; ",
                    upgrade_hint(Deps)]}];
                lt -> [{warning, "Upgrade advice", "project CLI is newer than the global CLI; update the global installation"}];
                eq -> [] end;
            _ -> [] end;
        false -> []
    end.
%% New releases reach apps only as packages, so a Git app has to move first.
upgrade_hint(Deps) ->
    case lists:any(fun({_, Source}) -> url(Source) =/= none andalso not separate(Source) end, Deps) of
        true -> "run zev registry to move this app to package versions";
        false -> "run zev upgrade to align supported pins"
    end.
semver("~> " ++ V) -> zev_cli_deps:semver("v" ++ V);
semver([$v | _] = V) -> zev_cli_deps:semver(V);
semver(V) when is_list(V) -> zev_cli_deps:semver("v" ++ V);
semver(_) -> error.

tool("deno", false) -> {info, "Deno", "unused (no deno.json or deno.jsonc)"};
tool(Name, true) ->
    Label = case Name of "deno" -> "Deno"; _ -> Name end,
    case os:find_executable(Name) of
        false -> {error, Label, "missing on PATH"};
        Exe ->
            Args = case Name of "rebar3" -> ["version"]; _ -> ["--version"] end,
            case command(Exe, Args, "/", [{"REBAR_CONFIG", "/dev/null"},
                    {"REBAR_GLOBAL_CONFIG_DIR", "/"}], 10000) of
                {0, Output} -> {ok, Label, [first_line(Output), "  ", Exe]};
                _ -> {error, Label, ["cannot run version check  ", Exe]}
            end
    end.
first_line(Output) -> hd(binary:split(string:trim(Output), <<"\n">>)).
deno_used(Root) -> lists:any(fun(P) -> filelib:is_regular(filename:join(Root, P)) end,
    ["deno.json", "deno.jsonc"]).

tailwind(Root) ->
    case file:consult(filename:join(Root, "tailwind.config")) of
        {error, enoent} -> {info, "Tailwind compiler", "unused (no tailwind.config)"};
        {ok, [#{version := V, checksums := Checksums}]} ->
            try
                Asset = platform(),
                SHA = maps:get(Asset, Checksums),
                Exe = filename:join([Root, "_build/tailwind", V, Asset]),
                case file:read_link_info(Exe) of
                    {error, enoent} -> {error, "Tailwind compiler", [V, " missing cache; build separately to download and verify"]};
                    {ok, #file_info{type = regular, mode = Mode}} ->
                        {ok, Data} = file:read_file(Exe),
                        case {binary:encode_hex(crypto:hash(sha256, Data), lowercase) =:= SHA, Mode band 8#111} of
                            {true, Bits} when Bits =/= 0 -> {ok, "Tailwind compiler", [V, " cached, checksum ok  ", Exe]};
                            {true, 0} -> {error, "Tailwind compiler", [V,
                                " cached, checksum ok, executable permission missing; the next build restores it"]};
                            _ -> {error, "Tailwind compiler", [V, " cached, checksum mismatch; remove cache and rebuild separately"]}
                        end;
                    _ -> {error, "Tailwind compiler", "cache is not a readable regular file"}
                end
            catch _:_ -> {error, "Tailwind compiler", "invalid config or unsupported platform/checksum"} end;
        _ -> {error, "Tailwind compiler", "cannot read tailwind.config"}
    end.
%% Match zev_tailwind's cache naming without loading a potentially older dependency.
platform() ->
    Arch = erlang:system_info(system_architecture),
    CPU = case re:run(Arch, "^(aarch64|arm64)", [{capture, none}]) of
        match -> "arm64";
        nomatch -> true = lists:prefix("x86_64", Arch) orelse lists:prefix("amd64", Arch), "x64"
    end,
    case os:type() of
        {unix, darwin} -> "tailwindcss-macos-" ++ CPU;
        {unix, linux} -> "tailwindcss-linux-" ++ CPU ++
            case filelib:wildcard("/lib/ld-musl-*.so.1") of [] -> ""; _ -> "-musl" end;
        {win32, _} when CPU =:= "x64" -> "tailwindcss-windows-x64.exe"
    end.

repository() -> "git@github.com:hegyessy/zev.git".
git([], _) -> [{info, "Git access", "no Git framework dependency declared"}];
git(URLs, Root) ->
    case os:find_executable("git") of
        false -> [{error, "Git access", "git missing on PATH"}];
        Exe -> [git_check(Exe, U, Root) || U <- URLs]
    end.
git_check(Exe, URL, Root) ->
    %% Let Git select its configured SSH command/key, including core.sshCommand,
    %% GIT_SSH and GIT_SSH_COMMAND. The deadline bounds even an SSH prompt.
    Env = [{"GIT_TERMINAL_PROMPT", "0"}, {"GCM_INTERACTIVE", "never"}],
    case command(Exe, ["-c", "credential.interactive=false", "ls-remote", "--", URL, "HEAD"], Root, Env, 10000) of
        {0, _} -> {ok, "Git access", ["ok (configured Git mirrors honored)  ", redact(URL)]};
        {timeout, _} -> {error, "Git access", ["timed out after 10s  ", redact(URL)]};
        _ -> {error, "Git access", ["failed; check Git network/authentication separately  ", redact(URL)]}
    end.
redact(URL) ->
    %% Do not include URL credentials, query tokens, or raw Git/SSH error output.
    Clean = re:replace(URL, "(://)[^/@]+@", "\\1[redacted]@", [global, {return, list}]),
    hd(string:split(hd(string:split(Clean, "?")), "#")).
command(Exe, Args, Cwd, Env, Timeout) ->
    try
        Port = open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout,
            {args, Args}, {cd, Cwd}, {env, Env}]),
        collect(Port, [], erlang:monotonic_time(millisecond) + Timeout)
    catch _:_ -> {error, <<>>} end.
collect(Port, Acc, Deadline) ->
    receive
        {Port, {data, Data}} -> collect(Port, [Data | Acc], Deadline);
        {Port, {exit_status, Status}} -> {Status, iolist_to_binary(lists:reverse(Acc))}
    after max(0, Deadline - erlang:monotonic_time(millisecond)) ->
        %% Closing a pipe alone can leave a blocked SSH child; terminate its owner.
        case erlang:port_info(Port, os_pid) of
            {os_pid, Pid} -> terminate(Pid);
            _ -> ok
        end,
        try port_close(Port) catch error:badarg -> ok end, {timeout, <<>>}
    end.
terminate(Pid) ->
    case os:find_executable("kill") of
        false -> ok;
        Exe ->
            P = open_port({spawn_executable, Exe}, [exit_status, {args, ["-TERM", integer_to_list(Pid)]}]),
            receive {P, {exit_status, _}} -> ok after 1000 -> try port_close(P) catch error:badarg -> ok end, ok end
    end.
