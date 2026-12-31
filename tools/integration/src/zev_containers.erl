%% Opt-in Apple container checks. No host build or private dependency is needed.
-module(zev_containers).
-include_lib("kernel/include/file.hrl").
-export([main/2, snapshot/2, source_path/1, options/1, experimental_dockerfile/1]).

main(_, ["--help"]) ->
    io:put_chars(usage() ++ "\n"
        "Requires macOS, Apple container 1.5+, a running container system, OTP 28+ and Git.\n"
        "Runs Linux EUnit, standalone distribution checks, and a generated production image.\n"
        "amd64 is an opt-in emulation feasibility check; arm64 is the native baseline.\n"
        "--experimental-jit-single applies +JMsingle true only to AMD64 verification VMs.\n"
        "Translated results do not replace native AMD64 verification.\n");
main(Root, ["--linux"]) -> linux(Root);
main(Root, Args) ->
    Options = options(Args),
    prerequisites(Root),
    Base = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-containers-" ++ os:getpid()),
    ok = file:make_dir(Base),
    ok = file:change_mode(Base, 8#700),
    Prefix = "zev-check-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:system_time(second)),
    Names0 = #{tests => Prefix ++ "-tests", fixture => Prefix ++ "-fixture", app => Prefix ++ "-app",
        context => Prefix ++ "-context"},
    Names = case maps:get(arch, Options) of
        "arm64" -> Names0;
        "amd64" -> Names0#{arch => Prefix ++ "-arch"}
    end,
    Images = #{tests => "localhost/" ++ Prefix ++ "-tests:local", app => "localhost/" ++ Prefix ++ "-app:local",
        context => "localhost/" ++ Prefix ++ "-context:local"},
    try verify(Root, Base, Names, Images, Options)
    after
        [cleanup(["container", "delete", "--force", Name], Root) || Name <- maps:values(Names)],
        case maps:get(keep_images, Options) of
            true -> io:format("Kept images: ~tp~n", [maps:values(Images)]);
            false -> [cleanup(["container", "image", "delete", "--force", Image], Root) || Image <- maps:values(Images)]
        end,
        case file:del_dir_r(Base) of
            ok -> ok;
            {error, Reason} -> io:format(standard_error, "Could not remove ~s: ~tp~n", [Base, Reason])
        end
    end.

usage() -> "Usage: escript scripts/test_containers [--arch arm64|amd64] [--experimental-jit-single] [--keep-images]".

options(Args) ->
    Options = options(Args, #{arch => "arm64", keep_images => false, jit_single => false}),
    case Options of
        #{arch := "arm64", jit_single := true} -> error(experimental_jit_single_requires_amd64);
        _ -> Options
    end.

options([], Options) -> Options;
options(["--arch", Arch | Rest], Options) when Arch =:= "arm64"; Arch =:= "amd64" ->
    options(Rest, Options#{arch => Arch});
options(["--keep-images" | Rest], Options) -> options(Rest, Options#{keep_images => true});
options(["--experimental-jit-single" | Rest], Options) -> options(Rest, Options#{jit_single => true});
options(_, _) -> error(usage()).

vm_environment(#{jit_single := false}) -> [];
vm_environment(#{jit_single := true}) -> ["--env", "ERL_AFLAGS=+JMsingle true"].

prerequisites(Root) ->
    case os:type() of {unix, darwin} -> ok; _ -> error("Apple container requires macOS on Apple silicon") end,
    HostOtp = erlang:system_info(otp_release),
    case list_to_integer(HostOtp) >= 28 of
        true -> ok;
        false -> error({requires_host_otp_28_or_newer, HostOtp})
    end,
    [case os:find_executable(Name) of false -> error({required_on_path, Name}); _ -> ok end ||
        Name <- ["container", "git", "curl"]],
    Version = command(["container", "--version"], Root, [], 10000),
    case re:run(Version, ~B"version ([0-9]+)\.([0-9]+)\.([0-9]+)", [{capture, [1, 2], list}]) of
        {match, ["1", Minor]} ->
            case list_to_integer(Minor) >= 5 of true -> ok; false -> error({requires_apple_container_1_5, Version}) end;
        _ -> error({requires_apple_container_1_5, Version})
    end,
    case execute(["container", "system", "status"], Root, [], 15000, false) of
        {0, Status} -> io:put_chars(Status);
        {_, Status} -> error({container_system_unavailable,
            "Run container system start, then container system kernel set --recommended", Status})
    end,
    command(["sw_vers"], Root, [], 10000),
    command(["uname", "-m"], Root, [], 10000), ok.

verify(Root, Base, Names, Images, #{arch := Arch} = Options) ->
    io:format("Verification target linux/~ts; experimental JIT single mapping: ~p~n",
        [Arch, maps:get(jit_single, Options)]),
    command(["git", "rev-parse", "HEAD"], Root, [], 10000),
    command(["git", "status", "--short"], Root, [], 10000),
    arch_probe(Arch, maps:get(arch, Names, undefined), Root, Options),
    Source = filename:join(Base, "checkout"), Output = filename:join(Base, "output"),
    ok = file:make_dir(Source), ok = file:make_dir(Output),
    snapshot(Root, Source),
    Env = git_environment(),
    command(["git", "init", "-q", "-b", "main"], Source, Env, 10000),
    command(["git", "add", "."], Source, Env, 10000),
    command(["git", "-c", "commit.gpgsign=false", "commit", "-qm", "Isolated current checkout"], Source, Env, 10000),
    Tests = maps:get(tests, Images), AppImage = maps:get(app, Images),
    Uid = binary_to_list(string:trim(command(["id", "-u"], Root, [], 10000))),
    Gid = binary_to_list(string:trim(command(["id", "-g"], Root, [], 10000))),
    timed("Linux verification image build", fun() -> command(["container", "build", "--arch", Arch,
        "--cpus", "2", "--memory", "2G",
        "--build-arg", "VERIFY_UID=" ++ Uid, "--build-arg", "VERIFY_GID=" ++ Gid,
        "--progress", "plain", "-f", filename:join(Source, "tools/integration/containers/Dockerfile"),
        "-t", Tests, Source], Root, [], 1800000) end),
    command(["container", "image", "inspect", Tests], Root, [], 10000),
    timed("Linux EUnit and standalone distribution", fun() -> command(["container", "run", "--arch", Arch,
        "--name", maps:get(tests, Names), "--cpus", "2", "--memory", "4G", "--volume", Output ++ ":/output"]
        ++ vm_environment(Options) ++ [Tests], Root, [], 3600000) end),
    Fixture = maps:get(fixture, Names),
    command(["container", "run", "--arch", Arch, "--detach", "--name", Fixture,
        "--volume", Output ++ ":/output:ro", "--entrypoint", "/bin/busybox", Tests,
        "httpd", "-f", "-p", "8089", "-h", "/output"], Root, [], 60000),
    FixtureIp = ip(Fixture, Root),
    App = filename:join(Output, "container_app"),
    ok = registry_address(filename:join(App, "rebar.config"), "http://" ++ FixtureIp ++ ":8089/registry"),
    Dockerfile = verification_dockerfile(App, Base, Options),
    %% Poison tracked-looking nested input paths. The builder stage must never
    %% receive these files, while the production smoke retains public assets.
    Poison = ["config/.env", "config/secrets/private-token", "config/deploy.key", "_build/host-only"],
    [begin Path = filename:join(App, Name), ok = filelib:ensure_dir(Path),
        ok = file:write_file(Path, <<"HOST_PRIVATE_SENTINEL">>) end || Name <- Poison],
    %% A fresh build must install this invocation's unpublished packages, even
    %% when an earlier one used the same version.
    timed("Generated production image build", fun() -> command(["container", "build", "--no-cache", "--arch", Arch,
        "--cpus", "2", "--memory", "2G",
        "--progress", "plain",
        "-f", Dockerfile, "-t", AppImage, App], Root, [], 1800000) end),
    ContextImage = maps:get(context, Images),
    command(["container", "build", "--arch", Arch, "--cpus", "2", "--memory", "2G", "--target", "build", "--progress", "plain",
        "-f", Dockerfile, "--tag", ContextImage, App], Root, [], 1800000),
    command(["container", "run", "--arch", Arch, "--name", maps:get(context, Names),
        ContextImage, "/bin/sh", "-ec", "test ! -e /build/config/.env; "
        "test ! -e /build/config/secrets/private-token; test ! -e /build/config/deploy.key; "
        "test ! -e /build/_build/host-only; test -e /build/priv/static/site.css; "
        "test ! -e /root/.gitconfig; test ! -e /root/.ssh/known_hosts"], Root, [], 60000),
    command(["container", "image", "inspect", AppImage], Root, [], 10000),
    smoke(Root, maps:get(app, Names), AppImage, Arch, Options),
    io:format("Container checks passed on linux/~ts (experimental JIT single mapping: ~p).~n",
        [Arch, maps:get(jit_single, Options)]).

%% The image build reaches the packages through the fixture's own address.
registry_address(Config, Url) ->
    {ok, Bytes} = file:read_file(Config),
    Pattern = ~B"http://127\.0\.0\.1:[0-9]+",
    {match, [_]} = re:run(Bytes, Pattern, [global]),
    file:write_file(Config, re:replace(Bytes, Pattern, Url)).

verification_dockerfile(App, _, #{jit_single := false}) -> filename:join(App, "Dockerfile");
verification_dockerfile(App, Base, #{jit_single := true}) ->
    {ok, Bytes} = file:read_file(filename:join(App, "Dockerfile")),
    Path = filename:join(Base, "Dockerfile.experimental"),
    ok = file:write_file(Path, experimental_dockerfile(Bytes)),
    Path.

%% Change only this disposable build invocation. The generated recipe and the
%% image's runtime environment/vm.args keep their ordinary production defaults.
experimental_dockerfile(Bytes) ->
    Needle = <<"RUN bin/zev release\n">>,
    [_Before, _After] = binary:split(Bytes, Needle, [global]),
    binary:replace(Bytes, Needle, <<"RUN env ERL_AFLAGS='+JMsingle true' bin/zev release\n">>).

arch_probe("arm64", _, _, _) -> ok;
arch_probe("amd64", Name, Root, Options) ->
    %% Probe the upstream VM before investing in a complete emulated build.
    Args = ["container", "run", "--arch", "amd64", "--name", Name] ++ vm_environment(Options) ++ ["erlang:28.4.1",
        "erl", "-noshell", "-eval", "io:format(\"OTP ~s ~s~n\", [erlang:system_info(otp_release), erlang:system_info(system_architecture)]), halt()."],
    try timed("AMD64 OTP startup probe", fun() -> command(Args, Root, [], 60000) end)
    catch Class:Reason -> error({amd64_runtime_probe_failed,
        "OTP 28's JIT can fail under userspace emulation. Use the native arm64 baseline; "
        "see https://github.com/erlang/otp/issues/10355. Generated production VM defaults are unchanged.",
        Class, Reason}) end.

linux(Root) ->
    io:format("Linux OTP ~ts; ERTS ~ts~n", [erlang:system_info(otp_release), erlang:system_info(version)]),
    "28" = erlang:system_info(otp_release),
    command(["uname", "-a"], Root, [], 10000),
    command(["sh", "-ec", ". /etc/os-release; test \"$VERSION_CODENAME\" = trixie; cat /etc/os-release"], Root, [], 10000),
    command(["rebar3", "version"], Root, [], 10000),
    command(["rebar3", "eunit"], Root, [], 1800000),
    command(["escript", "scripts/test_distribution"], Root, [], 1800000),
    %% Reuse the same unpublished-checkout fixture as standalone checks.
    {ok, zev_tooling, Beam} = compile:file(filename:join(Root, "scripts/zev_tooling.erl"), [binary]),
    {module, zev_tooling} = code:load_binary(zev_tooling, "zev_tooling.erl", Beam),
    zev_tooling:load(Root, "tools/integration", ["compile"]),
    Env = zev_tool_guide:fixture(Root, "/output", "Container Test"),
    command([zev_tool_registry:source(Root, Env, "bin/zev"), "new", "container_app", "--tailwind"], "/output", Env, 180000),
    command(["bin/zev", "g", "page", "probe", "--path", "/probe/:name", "--script"],
        "/output/container_app", Env, 180000),
    Home = "/output/container_app/priv/views/home.mustache",
    {ok, HomeBytes} = file:read_file(Home),
    ok = file:write_file(Home, [HomeBytes, "\n<p class=\"underline\">Container asset build</p>\n"]),
    ok.

smoke(Root, Name, Image, Arch, Options) ->
    timed("Production boot and HTTP smoke", fun() ->
        {ok, Socket} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
        {ok, {_, Port}} = inet:sockname(Socket), ok = gen_tcp:close(Socket),
        %% Execute the documented Apple run recipe with only fixture values changed.
        {ok, Sample} = file:read_file(filename:join(Root, "docs/site/priv/docs/snippets/docker_apple_run.txt")),
        Replacements = [{<<"fieldnotes:local">>, list_to_binary(Image)},
            {<<"fieldnotes">>, list_to_binary(Name)},
            {<<"127.0.0.1:4000:8080">>, list_to_binary("127.0.0.1:" ++ integer_to_list(Port) ++ ":8097")},
            {<<"PORT=8080">>, <<"PORT=8097">>}, {<<"\\\n">>, <<" ">>}],
        Run = lists:foldl(fun({From, To}, Bytes) -> binary:replace(Bytes, From, To, [global]) end, Sample, Replacements),
        ["container", "run" | RunArgs] = string:lexemes(binary_to_list(Run), " \n"),
        command(["container", "run", "--arch", Arch] ++ vm_environment(Options) ++ RunArgs, Root, [], 60000),
        Base = "http://127.0.0.1:" ++ integer_to_list(Port),
        wait_http(Base ++ "/", Name, Root, erlang:monotonic_time(millisecond) + 60000),
        Home = command(["curl", "--fail", "--silent", "--show-error", Base ++ "/"], Root, [], 10000, false),
        true = binary:match(Home, <<"Welcome to container_app">>) =/= nomatch,
        command(["curl", "--fail", "--silent", "--show-error", Base ++ "/probe/Container"], Root, [], 10000),
        Css = command(["curl", "--fail", "--silent", "--show-error", Base ++ "/static/site.css"], Root, [], 10000),
        true = byte_size(Css) > 0,
        Built = command(["curl", "--fail", "--silent", "--show-error", Base ++ "/static/built/tailwind.css"], Root, [], 10000, false),
        true = binary:match(Built, <<".underline">>) =/= nomatch,
        Js = command(["curl", "--fail", "--silent", "--show-error", Base ++ "/static/pages/probe.js"], Root, [], 10000),
        true = byte_size(Js) > 0,
        command(["container", "exec", Name, "/bin/sh", "-ec",
            "test \"$(stat -c %u /proc/1)\" != 0; test ! -d /app/src; test ! -d /app/_build; "
            "test -z \"$(find /app/lib -name '*.erl' -type f -print -quit)\"; "
            "test ! -d /app/.git; test ! -e /root/.gitconfig; "
            "test \"$(stat -c %a:%u /home/app/.erlang.cookie)\" = 400:1000; "
            "! tr '\\0' '\\n' < /proc/1/cmdline | grep -qx -- -setcookie; "
            "test ! -e /usr/local/bin/rebar3; test ! -e /usr/bin/git; "
            "test -n \"$(find /app/lib -path '*/priv/views/*' -type f -print -quit)\"; "
            "{ ldd /app/erts-*/bin/beam.smp; ldd /app/lib/crypto-*/priv/lib/crypto.so; } > /tmp/libraries; "
            "cat /tmp/libraries; ! grep -q 'not found' /tmp/libraries"], Root, [], 10000),
        Otp = rpc(Name, "erlang", "system_info", "[otp_release]", Root, Options),
        <<"\"28\"">> = string:trim(Otp),
        Crypto = rpc(Name, "crypto", "supports", "[]", Root, Options),
        true = binary:match(Crypto, <<"sha256">>) =/= nomatch,
        <<"non_existing">> = string:trim(rpc(Name, "code", "which", "[zev_dev]", Root, Options)),
        <<"non_existing">> = string:trim(rpc(Name, "code", "which", "[zev_cli]", Root, Options)),
        command(["container", "stats", "--no-stream", "--format", "json", Name], Root, [], 10000)
    end),
    StopStart = erlang:monotonic_time(millisecond),
    timed("Graceful SIGTERM", fun() ->
        command(["container", "stop", "--time", "30", Name], Root, [], 40000)
    end),
    %% This small fixture must finish well before the runtime's forced-kill deadline.
    true = erlang:monotonic_time(millisecond) - StopStart < 15000,
    Logs = command(["container", "logs", Name], Root, [], 10000, false),
    io:put_chars(Logs),
    true = binary:match(Logs, <<"SIGTERM received - shutting down">>) =/= nomatch,
    Inspection = command(["container", "inspect", Name], Root, [], 10000, false),
    [Stopped] = json:decode(Inspection),
    <<"stopped">> = maps:get(<<"state">>, maps:get(<<"status">>, Stopped)),
    io:put_chars(Inspection), ok.

rpc(Name, Module, Function, Args, Root, Options) ->
    command(["container", "exec", "--env", "RELX_RPC_TIMEOUT=5"] ++ vm_environment(Options) ++ [Name,
        "/app/bin/container_app", "rpc", Module, Function, Args], Root, [], 15000).

wait_http(Url, Name, Root, Deadline) ->
    case execute(["curl", "--fail", "--silent", "--max-time", "2", Url], Root, [], 5000, false) of
        {0, _} -> ok;
        _ -> case erlang:monotonic_time(millisecond) < Deadline of
            true -> timer:sleep(250), wait_http(Url, Name, Root, Deadline);
            false ->
                _ = execute(["container", "logs", Name], Root, [], 10000, true),
                error({http_readiness_timeout, Url})
        end
    end.

ip(Name, Root) ->
    Json = command(["container", "inspect", Name], Root, [], 10000, false),
    [Container] = json:decode(Json),
    Networks = maps:get(<<"networks">>, maps:get(<<"status">>, Container)),
    [Network | _] = Networks,
    Address = maps:get(<<"ipv4Address">>, Network),
    hd(string:split(binary_to_list(Address), "/")).

snapshot(Root, Target) ->
    Names = binary:split(command(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
        Root, [], 10000, false), <<0>>, [global, trim_all]),
    [copy_source(filename:join(Root, Name), filename:join(Target, Name), Root) || Name <- lists:usort(Names), source_path(Name)], ok.

%% Even tracked local settings and host build output are excluded explicitly.
%% These checked-in localhost TLS keys are public test data, not credentials.
source_path(<<"apps/zev_supabase/test/fixtures/localhost.key">>) -> true;
source_path(<<"apps/zev_supabase_web/test/fixtures/localhost.key">>) -> true;
source_path(Name) ->
    lists:all(fun(Part) ->
        not lists:member(Part, [".git", "_build", "_checkouts", ".rebar3", ".aws", ".ssh", ".codex", ".agents",
            "data", "secrets", "node_modules", "erl_crash.dump", ".DS_Store", ".netrc", ".npmrc",
            ".pypirc", "id_rsa", "id_ed25519"]) andalso
        (not lists:prefix(".env", Part) orelse Part =:= ".env.example") andalso
        not lists:member(filename:extension(Part), [".pem", ".key", ".beam"])
    end, filename:split(binary_to_list(Name))).

copy_source(Source, Target, Root) ->
    case file:read_link_info(Source) of
        {error, enoent} -> ok;
        {ok, #file_info{type = regular, mode = Mode}} ->
            ok = filelib:ensure_dir(Target), {ok, _} = file:copy(Source, Target),
            ok = file:change_mode(Target, Mode);
        {ok, #file_info{type = symlink}} ->
            validate_link(Source, Root, []),
            {ok, Link} = file:read_link(Source), ok = filelib:ensure_dir(Target),
            ok = file:make_symlink(Link, Target);
        {ok, _} -> error({unsupported_source_type, Source})
    end.

validate_link(Source, Root, Seen) ->
    Failure = {source_symlink_not_allowed, Source},
    case lists:member(Source, Seen) of true -> error(Failure); false -> ok end,
    {ok, Link} = file:read_link(Source),
    case filename:pathtype(Link) of relative -> ok; _ -> error(Failure) end,
    Resolved = normalize(filename:absname(Link, filename:dirname(Source))),
    RootParts = filename:split(normalize(filename:absname(Root))),
    Parts = filename:split(Resolved),
    case lists:prefix(RootParts, Parts) andalso length(Parts) > length(RootParts) of
        true -> ok; false -> error(Failure)
    end,
    Relative = filename:join(lists:nthtail(length(RootParts), Parts)),
    case source_path(unicode:characters_to_binary(Relative)) of true -> ok; false -> error(Failure) end,
    case file:read_link_info(Resolved) of
        {ok, #file_info{type = symlink}} -> validate_link(Resolved, Root, [Source | Seen]);
        {ok, #file_info{type = regular}} -> ok;
        _ -> error(Failure)
    end.

normalize(Path) ->
    filename:join(lists:reverse(lists:foldl(fun
        (".", Acc) -> Acc;
        ("..", [_ | Rest]) -> Rest;
        (Part, Acc) -> [Part | Acc]
    end, [], filename:split(unicode:characters_to_list(Path))))).

%% Background maintenance could remove objects while the image build copies them.
git_environment() -> [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_NOSYSTEM", "1"},
    {"GIT_CONFIG_COUNT", "1"}, {"GIT_CONFIG_KEY_0", "maintenance.auto"}, {"GIT_CONFIG_VALUE_0", "false"},
    {"GIT_AUTHOR_NAME", "Container Test"}, {"GIT_COMMITTER_NAME", "Container Test"},
    {"GIT_AUTHOR_EMAIL", "test@example.invalid"}, {"GIT_COMMITTER_EMAIL", "test@example.invalid"}].

timed(Label, Fun) ->
    Start = erlang:monotonic_time(millisecond),
    try Fun()
    after io:format("~ts elapsed: ~.2f seconds~n",
        [Label, (erlang:monotonic_time(millisecond) - Start) / 1000]) end.

cleanup(Args, Root) ->
    try execute(Args, Root, [], 30000, false) of
        {0, _} -> ok;
        {_, Bytes} ->
            case re:run(Bytes, ~B"not.?found|does not exist|no such", [caseless]) of
                {match, _} -> ok;
                nomatch -> io:format(standard_error,
                    "Cleanup could not remove ~tp; check this scoped resource: ~ts~n", [Args, Bytes])
            end
    catch Class:Reason -> io:format(standard_error,
        "Cleanup failed for ~tp; check this scoped resource: ~p:~tp~n", [Args, Class, Reason]) end.
command(Args, Root, Env, Timeout) -> command(Args, Root, Env, Timeout, true).
command(Args, Root, Env, Timeout, Display) ->
    case execute(Args, Root, Env, Timeout, Display) of
        {0, Bytes} -> Bytes;
        {Status, Bytes} -> error({command_failed, Args, Status, Bytes})
    end.

execute([Program | Args], Root, Env, Timeout, Display) ->
    Exe = case filename:pathtype(Program) of
        absolute -> Program;
        _ -> case filename:split(Program) of
            [_] -> case os:find_executable(Program) of false -> error({required_on_path, Program}); Path -> Path end;
            _ -> filename:absname(Program, Root)
        end
    end,
    case Display of true -> io:format("Running ~tp~n", [[Program | Args]]); false -> ok end,
    Port = open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout,
        {cd, Root}, {args, Args}, {env, Env}]),
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    collect(Port, Deadline, Display, <<>>).

collect(Port, Deadline, Display, Tail) ->
    receive
        {Port, {data, Bytes}} ->
            case Display of true -> io:put_chars(Bytes); false -> ok end,
            All = <<Tail/binary, Bytes/binary>>,
            %% Streamed commands need only a diagnostic tail. Quiet captures
            %% (notably git's NUL-separated source inventory) need complete data.
            Kept = case {Display, byte_size(All)} of
                {true, Size} when Size > 8192 -> binary:part(All, Size - 8192, 8192);
                {false, Size} when Size > 1048576 -> port_close(Port), error(command_output_too_large);
                _ -> All
            end,
            collect(Port, Deadline, Display, Kept);
        {Port, {exit_status, Status}} -> {Status, Tail}
    after max(0, Deadline - erlang:monotonic_time(millisecond)) ->
        port_close(Port), error({command_timeout, Tail})
    end.
