%% Build-time only. A one-shot compiler writes privately; callers decide when to
%% publish. No shell interpolation, watcher, or tool is needed in a release.
-module(zev_tailwind).
-moduledoc """
Build-time integration with standalone Tailwind CSS.

`build/1` reads `tailwind.config`, verifies the pinned checksum, and publishes only
successful CSS. Compiler cache: project `_build/tailwind`. Missing compilers
download from official Tailwind GitHub releases; cached compilers are reverified
and work offline. Serving requires no compiler.

Tools controlling publication use `start/1`, consume port messages, then
`publish/1` after successful exit; `cancel/1` stops/cleans unfinished builds.
`zev add tailwind` creates the Erlang-term configuration with exact version,
platform SHA-256 checksums, and input/output paths.
""".
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([config/1, platform/0, start/1, publish/1, discard/1, cancel/1, build/1]).

-doc """
Reads/validates `Root/tailwind.config`: one map with exact `X.Y.Z` string
`version`, `checksums` keyed by compiler asset name, `input`, and `output`.
Returns the map or `none` if absent. Relative charlist paths must stay beneath
`assets/` (input) and `priv/static/built/` (output), excluding `.`/`..` components.
The platform checksum is validated at build start. Invalid configuration throws
`{tailwind_error, Message}`.
""".
config(Root) ->
    case file:consult(filename:join(Root, "tailwind.config")) of
        {error, enoent} -> none;
        {ok, [#{version := Version, checksums := Checksums, input := Input, output := Output} = Config]} ->
            true_or_fail(re:run(Version, ~S/^[0-9]+\.[0-9]+\.[0-9]+$/, [{capture, none}]) =:= match,
                "tailwind.config needs an exact Tailwind release version."),
            true_or_fail(is_map(Checksums), "tailwind.config needs release checksums."),
            relative(Input, "assets"), relative(Output, "priv/static/built"),
            Config;
        _ -> fail("Cannot read tailwind.config; expected one map with version, checksums, input, and output.")
    end.

relative(Path, Parent) when is_list(Path) ->
    Parts = filename:split(Path),
    true_or_fail(filename:pathtype(Path) =:= relative andalso
        lists:prefix(filename:split(Parent), Parts) andalso
        length(Parts) > length(filename:split(Parent)) andalso
        not lists:any(fun(P) -> P =:= ".." orelse P =:= "." end, Parts),
        "Tailwind input must be inside assets/ and output inside priv/static/built/." );
relative(_, _) -> fail("Tailwind paths must be relative strings.").

%% Build outputs and tool storage cannot write through a project symlink.
safe_path(Root, Relative) -> safe_parts(Root, filename:split(Relative)).
safe_parts(_, []) -> ok;
safe_parts(Parent, [Part | Rest]) ->
    Path = filename:join(Parent, Part),
    case file:read_link_info(Path) of
        {error, enoent} -> ok;
        {ok, #file_info{type = Type}} when Type =:= regular, Rest =:= [] -> ok;
        {ok, #file_info{type = directory}} -> safe_parts(Path, Rest);
        _ -> fail(io_lib:format("Tailwind refuses a symlink or non-directory build path: ~ts", [Path]))
    end.

-doc """
Returns this platform's compiler asset filename string, used as a `checksums` key.
Supports macOS/Linux ARM64/x64 and Windows x64; Linux selects musl when its loader
is found. Unsupported platforms throw `{tailwind_error, Message}`.
""".
platform() ->
    Arch = erlang:system_info(system_architecture),
    CPU = case re:run(Arch, "^(aarch64|arm64)", [{capture, none}]) of
        match -> "arm64";
        nomatch -> case lists:prefix("x86_64", Arch) orelse lists:prefix("amd64", Arch) of
            true -> "x64";
            false -> fail("No standalone Tailwind compiler for this CPU architecture.")
        end
    end,
    case os:type() of
        {unix, darwin} -> "tailwindcss-macos-" ++ CPU;
        {unix, linux} ->
            Musl = case filelib:wildcard("/lib/ld-musl-*.so.1") of [] -> ""; _ -> "-musl" end,
            "tailwindcss-linux-" ++ CPU ++ Musl;
        {win32, _} when CPU =:= "x64" -> "tailwindcss-windows-x64.exe";
        _ -> fail("This platform has no supported standalone Tailwind compiler.")
    end.

-doc """
Starts the compiler in project `Root`; returns `none` without configuration,
otherwise a handle with `port`, `stage`, `output` for `publish/1`, `discard/1`, or
`cancel/1`. Caller owns the port and receives `{Port, {data, Binary}}` and
`{Port, {exit_status, Code}}`. Zero exit permits publication; does not wait,
set a timeout, or alter public output.

Installation may perform network/file I/O before returning. Configured checksums
are mandatory and verified before execution. Configuration/download/verification
failures throw `{tailwind_error, Message}`; OS/file operations may raise other errors.
""".
start(Root0) ->
    Root = filename:absname(Root0),
    case config(Root) of
        none -> none;
        #{input := Input, output := Output} = Config ->
            safe_path(Root, Input), safe_path(Root, Output),
            safe_path(Root, "_build/tailwind/unused"),
            Exe = compiler(Root, Config),
            Stage = filename:join([Root, "_build", "tailwind", "css-" ++ unique() ++ ".css"]),
            check(filelib:ensure_dir(Stage), Stage),
            try
                Port = open_port({spawn_executable, Exe}, [binary, exit_status,
                    stderr_to_stdout, {cd, Root},
                    {args, ["--input", Input, "--output", Stage, "--minify"]}]),
                #{port => Port, stage => Stage, output => filename:join(Root, Output)}
            catch C:R:S -> file:delete(Stage), erlang:raise(C, R, S) end
    end.

compiler(Root, #{version := Version, checksums := Checksums}) ->
    Asset = platform(),
    SHA = maps:get(Asset, Checksums, undefined),
    true_or_fail(is_binary(SHA) andalso byte_size(SHA) =:= 64 andalso
        re:run(SHA, "^[0-9a-f]{64}$", [{capture, none}]) =:= match,
        "tailwind.config is missing the SHA-256 checksum for this platform."),
    Exe = filename:join([Root, "_build", "tailwind", Version, Asset]),
    safe_path(Root, filename:join(["_build", "tailwind", Version, Asset])),
    case file:read_link_info(Exe) of
        {error, enoent} -> install(Exe, Version, Asset, SHA);
        {ok, #file_info{type = regular}} -> verify(Exe, SHA);
        _ -> fail("Tailwind compiler cache must be a regular file; remove it and retry.")
    end,
    %% Offline copies may arrive without their executable permission bit.
    check(file:change_mode(Exe, 8#755), Exe),
    Exe.

install(Exe, Version, Asset, SHA) ->
    check(filelib:ensure_dir(Exe), Exe),
    Temp = Exe ++ ".download-" ++ unique(),
    io:format("Tailwind: downloading ~s (~s); verifying SHA-256.~n", [Version, Asset]),
    try
        {ok, _} = application:ensure_all_started(inets),
        {ok, _} = application:ensure_all_started(ssl),
        URL = "https://github.com/tailwindlabs/tailwindcss/releases/download/v" ++ Version ++ "/" ++ Asset,
        TLS = [{verify, verify_peer}, {cacerts, public_key:cacerts_get()},
            {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}],
        case httpc:request(get, {URL, []}, [{ssl, TLS}, {timeout, 180000}, {connect_timeout, 15000}],
                [{stream, Temp}]) of
            {ok, saved_to_file} -> ok;
            Error -> fail(io_lib:format("Cannot download Tailwind (~tp). Check network access and retry; cached tools work offline.", [Error]))
        end,
        verify(Temp, SHA),
        check(file:change_mode(Temp, 8#755), Temp),
        check(file:rename(Temp, Exe), Exe)
    after file:delete(Temp) end.

verify(Path, SHA) ->
    {ok, Io} = file:open(Path, [read, binary, raw]),
    Actual = try hash(Io, crypto:hash_init(sha256)) after file:close(Io) end,
    true_or_fail(binary:encode_hex(Actual, lowercase) =:= SHA,
        "Tailwind compiler checksum mismatch. Remove the cached compiler and retry; no unverified compiler was executed.").
hash(Io, Context) ->
    case file:read(Io, 1048576) of
        eof -> crypto:hash_final(Context);
        {ok, Bytes} -> hash(Io, crypto:hash_update(Context, Bytes));
        {error, Reason} -> fail(io_lib:format("Cannot verify compiler: ~p", [Reason]))
    end.

-doc """
Publishes completed CSS by atomic rename beside the output; returns `ok`.
Requires a `start/1` handle after observed zero exit; does not wait/check exit.
Publication failures throw `{tailwind_error, Message}`. Directory creation can fail before
staging cleanup starts; call `cancel/1` in the caller's `after` to attempt cleanup.
""".
publish(#{stage := Stage, output := Output}) ->
    check(filelib:ensure_dir(Output), Output),
    %% Stage beside the destination for an atomic rename, even if _build is on
    %% another filesystem. Never truncate the last successful public stylesheet.
    Temp = Output ++ ".zev-" ++ unique(),
    try
        case file:copy(Stage, Temp) of {ok, _} -> ok; {error, R} -> fail(io_lib:format("Cannot stage CSS: ~p", [R])) end,
        check(file:rename(Temp, Output), Output)
    after file:delete(Temp), discard(#{stage => Stage}) end.
-doc """
Attempts staged CSS deletion; returns `ok`, ignoring deletion errors.
Does not stop the compiler; use `cancel/1` if it may still run.
""".
discard(#{stage := Stage}) -> file:delete(Stage), ok.

-doc """
Stops any remaining build process, closes its port, discards staged CSS;
returns `ok`. Accepts a `start/1` handle. Normally called in `after`, including
after successful publication. Uses platform commands to terminate processes.
""".
cancel(#{port := Port} = Build) ->
    case erlang:port_info(Port, os_pid) of
        {os_pid, Pid} -> kill(Pid);
        undefined -> ok
    end,
    try port_close(Port) catch error:badarg -> ok end,
    discard(Build).
kill(Pid) ->
    {Exe, Args} = case os:type() of
        {win32, _} -> {os:find_executable("taskkill"), ["/PID", integer_to_list(Pid), "/T", "/F"]};
        _ -> {"/bin/kill", ["-TERM", integer_to_list(Pid)]}
    end,
    case Exe of
        false -> ok;
        _ ->
            Killer = open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout, {args, Args}]),
            killed(Killer)
    end.
killed(Port) -> receive
    {Port, {data, _}} -> killed(Port);
    {Port, {exit_status, _}} -> ok
    after 2000 -> try port_close(Port) catch error:badarg -> ok end
end.

-doc """
Synchronously builds/publishes CSS; returns `ok`, including without `tailwind.config`.
Writes compiler output to caller stdout. Compilation has a three-minute deadline
after startup. Nonzero exit/timeout throws `{tailwind_error, Message}`, preserving
previous CSS. Compiler/staging cleanup runs on success/failure.
Installation/verification errors: `start/1`.
""".
build(Root) ->
    case start(Root) of
        none -> ok;
        #{port := Port} = Build ->
            try wait(Port), publish(Build)
            after cancel(Build) end
    end.
wait(Port) -> wait(Port, erlang:monotonic_time(millisecond) + 180000).
wait(Port, Deadline) -> receive
    {Port, {data, Data}} -> io:put_chars(Data), wait(Port, Deadline);
    {Port, {exit_status, 0}} -> ok;
    {Port, {exit_status, Status}} -> fail(io_lib:format("Tailwind compilation failed (exit ~p). Fix the CSS and retry.", [Status]))
    after max(0, Deadline - erlang:monotonic_time(millisecond)) -> fail("Tailwind compilation timed out.")
end.
unique() -> os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic])).
check(ok, _) -> ok;
check({error, Reason}, Path) -> fail(io_lib:format("Cannot write ~ts: ~p", [Path, Reason])).
true_or_fail(true, _) -> ok;
true_or_fail(false, Message) -> fail(Message).
fail(Message) -> throw({tailwind_error, Message}).
