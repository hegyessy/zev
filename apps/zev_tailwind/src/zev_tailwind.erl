%% Build-time only. A one-shot compiler writes privately; callers decide when to
%% publish. No shell interpolation, watcher, or tool is needed in a release.
-module(zev_tailwind).
-moduledoc """
Build-time integration with standalone Tailwind CSS.

`build/1` reads `tailwind.config`, verifies the pinned checksum, and publishes only
successful CSS. Compiler cache: project `_build/tailwind`. Missing compilers
download from official Tailwind GitHub releases; cached compilers are reverified
and work offline. The download limit is 256 MiB. A failed download
discards the staged file and leaves the cache unchanged. Downloads use
HTTPS with HTTP/1.0 identity responses from GitHub release hosts.
Serving requires no compiler.

Tools controlling publication use `start/1`, consume port messages, then
`publish/1` after successful exit; `cancel/1` stops/cleans unfinished builds.
`zev add tailwind` creates the Erlang-term configuration with exact version,
platform SHA-256 checksums, and input/output paths.
""".
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-ifdef(TEST).
-export([install_url/5, tls_options/1]).
-endif.
-export([config/1, platform/0, start/1, publish/1, discard/1, cancel/1, build/1]).

-doc """
Reads/validates `Root/tailwind.config`: one map with exact `X.Y.Z` string
`version`, `checksums` keyed by compiler asset name, `input`, and `output`.
Returns the map or `none` if absent. Relative charlist paths must stay beneath
`assets/` (input) and `priv/static/built/` (output), excluding `.`/`..` components.
The platform checksum is validated at build start. Invalid configuration throws
`{tailwind_error, Message}` with a flat string. Unknown keys are rejected.
""".
-spec config(file:filename_all()) -> map() | none.
config(Root) ->
    case file:consult(filename:join(Root, "tailwind.config")) of
        {error, enoent} -> none;
        {ok, [#{version := Version, checksums := Checksums, input := Input, output := Output} = Config]} ->
            true_or_fail(map_size(Config) =:= 4, "Unknown setting in tailwind.config."),
            true_or_fail(valid_version(Version),
                "tailwind.config needs an exact Tailwind release version."),
            true_or_fail(is_map(Checksums), "tailwind.config needs release checksums."),
            relative(Input, "assets"), relative(Output, "priv/static/built"),
            Config;
        _ -> fail("Cannot read tailwind.config; expected one map with version, checksums, input, and output.")
    end.

valid_version(Value) when is_binary(Value); is_list(Value) ->
    try re:run(Value, ~S/^[0-9]+\.[0-9]+\.[0-9]+\z/, [{capture, none}]) =:= match
    catch error:badarg -> false end;
valid_version(_) -> false.

relative(Path, Parent) when is_list(Path) ->
    true_or_fail(lists:all(fun(C) -> is_integer(C) andalso C > 0 andalso C =< 16#10ffff end, Path),
        "Tailwind paths must be relative strings."),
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
-spec platform() -> string().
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
-spec start(file:filename_all()) -> none | #{port := port(), stage := file:filename_all(), output := file:filename_all()}.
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

compiler(Root, #{version := VersionText, checksums := Checksums}) ->
    %% Both the cache path and download URL need the same flat ASCII string.
    Version = binary_to_list(iolist_to_binary(VersionText)),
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
    io:format("Tailwind: downloading ~s (~s); verifying SHA-256.~n", [Version, Asset]),
    {ok, _} = application:ensure_all_started(ssl),
    URL = "https://github.com/tailwindlabs/tailwindcss/releases/download/v" ++ Version ++ "/" ++ Asset,
    TLS = tls_options(public_key:cacerts_get()),
    install_url(URL, {ssl, TLS}, Exe, SHA, 256 * 1024 * 1024).

-doc false.
tls_options(CAs) ->
    [{verify, verify_peer}, {cacerts, CAs},
        {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}].

-doc false.
install_url(URL, Options, Exe, SHA, Limit) ->
    Temp = Exe ++ ".download-" ++ unique(),
    case file:open(Temp, [write, exclusive, binary, raw]) of
        {ok, File} ->
            try
                try download(URL, Options, File, Limit)
                after check(file:close(File), Temp) end,
                verify(Temp, SHA),
                check(file:change_mode(Temp, 8#755), Temp),
                check(file:rename(Temp, Exe), Exe)
            after file:delete(Temp) end;
        Error -> check(Error, Temp)
    end.

%% This downloader only needs a single release asset. Request a close-delimited
%% or fixed-length identity response. Stop at the status line on failure:
%% httpc's streaming mode would buffer non-success bodies in the client.
download(URL, Transport, File, Limit) ->
    Deadline = erlang:monotonic_time(millisecond) + 180000,
    try fetch(URL, Transport, File, Limit, Deadline, 5)
    catch
        throw:{tailwind_error, _} = Failure -> throw(Failure);
        _:_ -> download_failed()
    end.

fetch(URL, {Mod, TLS} = Transport, File, Limit, Deadline, Redirects) ->
    #{scheme := "https", host := Host, path := Path} = Uri = uri_string:parse(URL),
    true = Host =/= [] andalso not maps:is_key(userinfo, Uri),
    true = lists:all(fun(C) -> C > 32 andalso C < 127 end, URL),
    Target = case Uri of #{query := Q} -> [Path, $?, Q]; _ -> Path end,
    Port = maps:get(port, Uri, 443),
    true = Mod =:= gen_tcp orelse (Port =:= 443 andalso
        (Host =:= "github.com" orelse lists:suffix(".githubusercontent.com", Host))),
    Opts = [binary, {active, false}, {packet, http_bin}, {packet_size, 16384},
        {send_timeout, min(15000, remaining(Deadline))} | TLS],
    {ok, Socket} = Mod:connect(Host, Port, Opts, min(15000, remaining(Deadline))),
    Result = try
        ok = Mod:send(Socket, ["GET ", Target, " HTTP/1.0\r\nHost: ", Host,
            "\r\nUser-Agent: zev\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n"]),
        {ok, {http_response, _, Status, _}} = Mod:recv(Socket, 0, remaining(Deadline)),
        case Status of
            200 ->
                Headers = headers(Mod, Socket, Deadline, 64, #{}),
                false = maps:is_key('Transfer-Encoding', Headers),
                Length = case maps:find('Content-Length', Headers) of
                    error -> unknown;
                    {ok, Value} when byte_size(Value) =< 16 -> binary_to_integer(Value)
                end,
                case is_integer(Length) andalso Length > Limit of true -> too_large(); false -> ok end,
                Set = case Mod of ssl -> ssl; gen_tcp -> inet end,
                ok = Set:setopts(Socket, [{packet, raw}]),
                receive_file(Mod, Socket, File, Limit, Length, Deadline);
            Code when Code =:= 301; Code =:= 302; Code =:= 303; Code =:= 307; Code =:= 308 ->
                #{'Location' := Location} = headers(Mod, Socket, Deadline, 64, #{}),
                {redirect, Location};
            _ -> fail(io_lib:format("Cannot download Tailwind (HTTP ~b). Check network access and retry.", [Status]))
        end
    after Mod:close(Socket) end,
    case Result of
        ok -> ok;
        {redirect, Next} when Redirects > 0 ->
            fetch(uri_string:resolve(binary_to_list(Next), URL), Transport, File, Limit, Deadline, Redirects - 1)
    end.

headers(Mod, Socket, Deadline, Left, Acc) when Left > 0 ->
    case Mod:recv(Socket, 0, remaining(Deadline)) of
        {ok, http_eoh} -> Acc;
        {ok, {http_header, _, Key, _, Value}} when Key =:= 'Content-Length';
                Key =:= 'Transfer-Encoding'; Key =:= 'Location' ->
            false = maps:is_key(Key, Acc),
            headers(Mod, Socket, Deadline, Left - 1, Acc#{Key => Value});
        {ok, {http_header, _, _, _, _}} -> headers(Mod, Socket, Deadline, Left - 1, Acc)
    end.

remaining(Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        N when N > 0 -> N;
        _ -> download_failed()
    end.

receive_file(_, _, _, _, 0, _) -> ok;
receive_file(Mod, Socket, File, Left, Length, Deadline) ->
    case Mod:recv(Socket, 0, remaining(Deadline)) of
        {ok, Part} when byte_size(Part) > Left -> too_large();
        {ok, Part} when Length =:= unknown; byte_size(Part) =< Length ->
            check(file:write(File, Part), "staged Tailwind compiler"),
            Next = case Length of unknown -> unknown; _ -> Length - byte_size(Part) end,
            receive_file(Mod, Socket, File, Left - byte_size(Part), Next, Deadline);
        {error, closed} when Length =:= unknown -> ok;
        _ -> download_failed()
    end.

too_large() -> fail("Tailwind download is too large. Check the configured version and retry.").
download_failed() -> fail("Cannot download Tailwind. Check network access and retry. Cached tools work offline.").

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
-spec publish(#{stage := file:filename_all(), output := file:filename_all(), _ => _}) -> ok.
publish(#{stage := Stage, output := Output}) ->
    check(filelib:ensure_dir(Output), Output),
    %% Stage beside the destination for an atomic rename, even if _build is on
    %% another filesystem. Never truncate the last successful public stylesheet.
    Suffix = ".zev-" ++ unique(),
    Temp = case is_binary(Output) of
        true -> iolist_to_binary([Output, Suffix]);
        false -> Output ++ Suffix
    end,
    try
        case file:copy(Stage, Temp) of {ok, _} -> ok; {error, R} -> fail(io_lib:format("Cannot stage CSS: ~p", [R])) end,
        check(file:rename(Temp, Output), Output)
    after file:delete(Temp), discard(#{stage => Stage}) end.
-doc """
Attempts staged CSS deletion; returns `ok`, ignoring deletion errors.
Does not stop the compiler; use `cancel/1` if it may still run.
""".
-spec discard(#{stage := file:filename_all(), _ => _}) -> ok.
discard(#{stage := Stage}) -> file:delete(Stage), ok.

-doc """
Stops the compiler group, waits for port termination and discards staged CSS.
Throws `{tailwind_error, Message}` if exit cannot be confirmed. Otherwise
returns `ok`. Accepts a `start/1` handle. Normally called in `after`, including
after successful publication. Uses platform commands to terminate processes.
""".
-spec cancel(#{port := port(), stage := file:filename_all(), _ => _}) -> ok.
cancel(#{port := Port} = Build) ->
    try
        case stop_compiler(Port) of
            ok -> ok;
            timeout -> fail("Compiler exit unconfirmed. Check for remaining processes before retrying.")
        end
    after discard(Build) end.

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

-doc """
Synchronously builds/publishes CSS; returns `ok`, including without `tailwind.config`.
Writes compiler output to caller stdout. Compilation has a three-minute deadline
after startup. Nonzero exit/timeout throws `{tailwind_error, Message}`, preserving
previous CSS. Compiler/staging cleanup runs on success/failure.
Installation/verification errors: `start/1`.
""".
-spec build(file:filename_all()) -> ok.
build(Root) ->
    case start(Root) of
        none -> ok;
        #{port := Port} = Build ->
            try wait(Port), publish(Build)
            after cancel(Build) end
    end.
wait(Port) -> wait(Port, erlang:monotonic_time(millisecond) + 180000).
wait(Port, Deadline) ->
    true_or_fail(erlang:monotonic_time(millisecond) < Deadline, "Tailwind compilation timed out."),
    receive
    {Port, {data, Data}} -> compiler_output(Data), wait(Port, Deadline);
    {Port, {exit_status, 0}} -> ok;
    {Port, {exit_status, Status}} -> fail(io_lib:format("Tailwind compilation failed (exit ~p). Fix the CSS and retry.", [Status]))
    after max(0, Deadline - erlang:monotonic_time(millisecond)) -> fail("Tailwind compilation timed out.")
end.
unique() -> os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic])).
check(ok, _) -> ok;
check({error, Reason}, Path) -> fail(io_lib:format("Cannot write ~ts: ~p", [Path, Reason])).
true_or_fail(true, _) -> ok;
true_or_fail(false, Message) -> fail(Message).
fail(Message) -> throw({tailwind_error, lists:flatten(Message)}).

%% A compiler can emit arbitrary bytes or split a Unicode character across
%% two port messages. Never replace its exit status with an I/O exception.
compiler_output(Data) ->
    case unicode:characters_to_binary(Data) of
        Data -> io:put_chars(Data);
        _ -> io:put_chars("[non-UTF-8 compiler output omitted]\n")
    end.
