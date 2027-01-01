%% Read-only release discovery from an app's configured Hex repository.
%% rebar3 still fetches and verifies every package it installs.
-module(zev_cli_registry).
-moduledoc false.
-compile(warn_missing_doc).
-export([published/2, tags/1, tags/2, configured/1, decode/3]).

-define(WIRE_LIMIT, 2 * 1024 * 1024).
-define(INFLATED_LIMIT, 8 * 1024 * 1024).

%% A version works only when every package the app uses was published with it.
published(Repository, Deps) ->
    Found = [{Name, tags(Repository, Name)} || #{name := Name} <- Deps],
    case [atom_to_list(Name) || {Name, []} <- Found] of
        [] -> ok;
        Missing -> fail(["These packages have no active registry releases: ", lists:join(", ", Missing),
            ". They may be renamed or unreleased. Update or remove them in rebar.config, then retry."])
    end,
    [{_, First} | Rest] = Found,
    case [Tag || Tag <- First, lists:all(fun({_, Tags}) -> lists:member(Tag, Tags) end, Rest)] of
        [] -> fail("No single release contains every Ze'ev package this app uses. Check the release notes for renamed packages.");
        Tags -> Tags
    end.

%% List active releases of the main package.
tags(Config) ->
    case tags(Config, zev) of
        [] -> fail("The package registry has no Ze'ev releases. Check repo_url in rebar.config.");
        Tags -> Tags
    end.

%% An unpublished package has no versions.
tags(Config, Package) ->
    #{repo_url := Url, repo_public_key := Pem} = repository(Config),
    %% The key is the app's own text: report it before asking the registry.
    Key = public_key(Pem),
    Name = atom_to_binary(Package),
    case fetch(binary_to_list(iolist_to_binary([string:trim(Url, trailing, "/"), "/packages/", Name]))) of
        missing -> [];
        Body -> ["v" ++ binary_to_list(V) || V <- versions(Body, Key, Name),
            zev_cli_deps:semver(<<"v", V/binary>>) =/= error]
    end.

configured(Config) -> repositories(Config) =/= [].

repositories(Config) ->
    Hex = proplists:get_value(hex, Config, []),
    [R || R = #{name := ~"zev", repo_url := U, repo_public_key := K} <- proplists:get_value(repos, Hex, []),
        is_binary(U), is_binary(K)].

repository(Config) ->
    case repositories(Config) of
        [Repository] -> Repository;
        _ -> fail("rebar.config needs one hex repository named zev, with repo_url and repo_public_key. Restore the hex entry before upgrading.")
    end.

fetch(Url) ->
    %% httpc buffers error bodies even with response streaming enabled.
    %% Read the status first and never receive a non-success body.
    Deadline = erlang:monotonic_time(millisecond) + 15000,
    try fetch(Url, Deadline, 5)
    catch
        throw:{cli_error, _} = Failure -> throw(Failure);
        _:_ -> unreachable()
    end.

fetch(Url, Deadline, Redirects) ->
    #{scheme := Scheme, host := Host, path := Path} = Uri = uri_string:parse(Url),
    true = Host =/= [] andalso not maps:is_key(userinfo, Uri),
    true = lists:all(fun(C) -> C > 32 andalso C < 127 end, Url),
    {Mod, Default, TLS} = case Scheme of
        "https" ->
            {ok, _} = application:ensure_all_started(ssl),
            {ssl, 443, httpc:ssl_verify_host_options(true)};
        "http" -> {gen_tcp, 80, []}
    end,
    Port = maps:get(port, Uri, Default),
    Server = case lists:member($:, Host) of true -> [$[, Host, $]]; false -> Host end,
    Authority = case Port of Default -> Server; _ -> [Server, $:, integer_to_list(Port)] end,
    Target = case Uri of #{query := Q} -> [Path, $?, Q]; _ -> Path end,
    Opts = [binary, {active, false}, {packet, http_bin}, {packet_size, 16384},
        {send_timeout, remaining(Deadline)} | TLS],
    {ok, Socket} = Mod:connect(Host, Port, Opts, min(10000, remaining(Deadline))),
    Result = try
        ok = Mod:send(Socket, ["GET ", Target, " HTTP/1.1\r\nHost: ", Authority,
            "\r\nUser-Agent: zev\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n"]),
        Conn = {Mod, Socket, Deadline},
        {http_response, _, Status, _} = read(Conn, 0),
        case Status of
            200 -> body(Conn, headers(Conn, 64, #{}));
            404 -> missing;
            Code when Code =:= 301; Code =:= 302; Code =:= 303; Code =:= 307; Code =:= 308 ->
                #{'Location' := Location} = headers(Conn, 64, #{}),
                {redirect, Location};
            _ -> fail(io_lib:format("The package registry answered ~b. Check repo_url in rebar.config.", [Status]))
        end
    after Mod:close(Socket) end,
    case Result of
        {redirect, LocationBin} when Redirects > 0 ->
            Next = uri_string:resolve(binary_to_list(LocationBin), Url),
            true = Scheme =/= "https" orelse lists:prefix("https://", Next),
            fetch(Next, Deadline, Redirects - 1);
        {redirect, _} -> unreachable();
        _ -> Result
    end.

remaining(Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        N when N > 0 -> N;
        _ -> unreachable()
    end.

read({Mod, Socket, Deadline}, Size) ->
    {ok, Data} = Mod:recv(Socket, Size, remaining(Deadline)),
    Data.

packet({Mod, Socket, _}, Mode) ->
    Set = case Mod of gen_tcp -> inet; ssl -> ssl end,
    ok = Set:setopts(Socket, [{packet, Mode}]).

headers(Conn, Left, Acc) when Left > 0 ->
    case read(Conn, 0) of
        http_eoh -> Acc;
        {http_header, _, Key, _, Value} when Key =:= 'Content-Length';
                Key =:= 'Transfer-Encoding'; Key =:= 'Location' ->
            false = maps:is_key(Key, Acc),
            headers(Conn, Left - 1, Acc#{Key => Value});
        {http_header, _, _, _, _} -> headers(Conn, Left - 1, Acc)
    end.

body(Conn, Headers) ->
    packet(Conn, raw),
    case {maps:find('Transfer-Encoding', Headers), maps:find('Content-Length', Headers)} of
        {error, error} -> until_closed(Conn, <<>>);
        {error, {ok, Value}} when byte_size(Value) =< 16 ->
            Size = binary_to_integer(Value),
            check_size(Size, ?WIRE_LIMIT),
            case Size of 0 -> <<>>; _ when Size > 0 -> read(Conn, Size) end;
        {{ok, Encoding}, error} ->
            ~"chunked" = string:lowercase(Encoding),
            chunks(Conn, <<>>)
    end.

until_closed({Mod, Socket, Deadline} = Conn, Body) ->
    case Mod:recv(Socket, 0, remaining(Deadline)) of
        {error, closed} -> Body;
        {ok, Part} ->
            check_size(byte_size(Body) + byte_size(Part), ?WIRE_LIMIT),
            until_closed(Conn, <<Body/binary, Part/binary>>)
    end.

chunks(Conn, Body) ->
    packet(Conn, line),
    Line = read(Conn, 0),
    N = byte_size(Line) - 2,
    <<Spec:N/binary, "\r\n">> = Line,
    [Hex | _] = binary:split(Spec, ~";"),
    true = byte_size(Hex) =< 16 andalso re:run(Hex, ~B"^[0-9a-fA-F]+$", [{capture, none}]) =:= match,
    Size = binary_to_integer(Hex, 16),
    check_size(byte_size(Body) + Size, ?WIRE_LIMIT),
    case Size of
        0 ->
            packet(Conn, httph_bin),
            _ = headers(Conn, 64, #{}),
            Body;
        _ when Size > 0 ->
            packet(Conn, raw),
            <<Part:Size/binary, "\r\n">> = read(Conn, Size + 2),
            chunks(Conn, <<Body/binary, Part/binary>>)
    end.

unreachable() -> fail("Cannot reach the package registry. Check your network and repo_url in rebar.config.").
too_large() -> fail("The package registry response is too large (2 MiB compressed, 8 MiB expanded). Nothing was changed.").
check_size(Size, Limit) when Size =< Limit -> ok;
check_size(_, _) -> too_large().

%% A registry file is gzipped protobuf: a signed envelope around a package,
%% https://github.com/hexpm/specifications/blob/main/registry-v2.md
decode(Body, Pem, Name) -> versions(Body, public_key(Pem), Name).

%% Each step fails for its own reason and says so. No message repeats the key
%% or the response: either may be private, and a response is untrusted text.
versions(Body, Key, Name) ->
    check_size(byte_size(Body), ?WIRE_LIMIT),
    {Payload, Signature} = try envelope(gunzip(Body))
        catch error:_ -> fail("The package registry did not answer with a registry index; a proxy or sign-in page may have answered instead. Check repo_url in rebar.config and your network. Nothing was changed.")
    end,
    %% A signature this key cannot even check is not a signature by this key.
    case try public_key:verify(Payload, sha512, Signature, Key) catch error:_ -> false end of
        true -> ok;
        false -> fail("The package registry response is not signed by repo_public_key in rebar.config. Nothing was changed.")
    end,
    try
        Package = fields(Payload),
        {values(2, Package), values(3, Package),
            [Version || Release <- values(1, Package), Version <- active_version(fields(Release))]}
    of
        {[Name], [~"zev"], Versions} -> Versions;
        _ -> fail("The package registry answered with the signed index of another package or repository. Check repo_url in rebar.config. Nothing was changed.")
    catch error:_ ->
        fail("The package registry index is signed by repo_public_key, but this zev cannot read its contents. Install the current zev CLI, then retry. Nothing was changed.")
    end.

%% One PEM entry holding a public key: the two forms a signature can be
%% checked with. Anything else, such as a private key or a certificate, never
%% verified a response before either.
public_key(Pem) ->
    try
        [{Type, _, not_encrypted} = Entry] = public_key:pem_decode(Pem),
        true = Type =:= 'SubjectPublicKeyInfo' orelse Type =:= 'RSAPublicKey',
        public_key:pem_entry_decode(Entry)
    catch error:_ ->
        fail("repo_public_key in rebar.config is malformed: it must be one PEM public key, copied whole with its BEGIN and END lines. Restore the hex entry, for example from the rebar.config of an app made with zev new. Nothing was changed.")
    end.

gunzip(Body) ->
    Z = zlib:open(),
    try
        ok = zlib:inflateInit(Z, 31, error),
        Data = inflate(Z, Body, 0, []),
        ok = zlib:inflateEnd(Z),
        Data
    after zlib:close(Z) end.

inflate(Z, Input, Size, Acc) ->
    {Status, Chunk} = zlib:safeInflate(Z, Input),
    Next = Size + iolist_size(Chunk),
    check_size(Next, ?INFLATED_LIMIT),
    case Status of
        continue -> inflate(Z, <<>>, Next, [Chunk | Acc]);
        finished -> iolist_to_binary(lists:reverse([Chunk | Acc]))
    end.

%% Only extract the two byte strings from Hex Signed before verification.
%% Do not build a field list or interpret any bytes of Package here.
envelope(<<10, Data/binary>>) ->
    {Payload, <<18, Rest/binary>>} = field(2, Data),
    {Signature, <<>>} = field(2, Rest),
    {Payload, Signature};
envelope(<<18, Data/binary>>) ->
    {Signature, <<10, Rest/binary>>} = field(2, Data),
    {Payload, <<>>} = field(2, Rest),
    {Payload, Signature}.

%% Hex Release.retired is optional field 4. Any retirement reason excludes it.
active_version(Release) ->
    case {values(1, Release), values(4, Release)} of
        {[Version], []} when is_binary(Version) -> [Version];
        {[_], [_]} -> []
    end.

values(Number, Fields) -> [V || {N, V} <- Fields, N =:= Number].

fields(<<>>) -> [];
fields(Data) ->
    {Tag, Rest} = varint(Data, 0, 0),
    {Value, Next} = field(Tag band 7, Rest),
    [{Tag bsr 3, Value} | fields(Next)].

field(0, Data) -> varint(Data, 0, 0);
field(2, Data) ->
    {Size, Rest} = varint(Data, 0, 0),
    <<Value:Size/binary, Next/binary>> = Rest,
    {Value, Next}.

%% The tenth byte of a uint64 may contribute only its low bit.
varint(<<Last, Rest/binary>>, 63, Acc) when Last < 2 -> {Acc bor (Last bsl 63), Rest};
varint(_, 63, _) -> error(invalid_varint);
varint(<<1:1, Bits:7, Rest/binary>>, Shift, Acc) -> varint(Rest, Shift + 7, Acc bor (Bits bsl Shift));
varint(<<0:1, Bits:7, Rest/binary>>, Shift, Acc) -> {Acc bor (Bits bsl Shift), Rest}.

fail(Message) -> throw({cli_error, lists:flatten(Message)}).
