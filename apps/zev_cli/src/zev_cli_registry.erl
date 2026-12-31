%% Read-only release discovery from an app's configured Hex repository.
%% rebar3 still fetches and verifies every package it installs.
-module(zev_cli_registry).
-moduledoc false.
-compile(warn_missing_doc).
-export([tags/1, tags/2, configured/1, decode/3]).

%% Every Ze'ev package shares one version, so the main package lists them all.
tags(Config) ->
    case tags(Config, zev) of
        [] -> fail("The package registry has no Ze'ev releases. Check repo_url in rebar.config.");
        Tags -> Tags
    end.

%% An unpublished package has no versions.
tags(Config, Package) ->
    #{repo_url := Url, repo_public_key := Key} = repository(Config),
    Name = atom_to_binary(Package),
    case fetch(binary_to_list(iolist_to_binary([string:trim(Url, trailing, "/"), "/packages/", Name]))) of
        missing -> [];
        Body -> ["v" ++ binary_to_list(V) || V <- decode(Body, Key, Name),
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
    {ok, _} = application:ensure_all_started([inets, ssl]),
    Tls = case Url of "https:" ++ _ -> [{ssl, httpc:ssl_verify_host_options(true)}]; _ -> [] end,
    Options = [{timeout, 15000}, {connect_timeout, 10000} | Tls],
    case httpc:request(get, {Url, [{"user-agent", "zev"}]}, Options, [{body_format, binary}]) of
        {ok, {{_, 200, _}, _, Body}} -> Body;
        {ok, {{_, 404, _}, _, _}} -> missing;
        {ok, {{_, Status, _}, _, _}} -> fail(io_lib:format("The package registry answered ~b. Check repo_url in rebar.config.", [Status]));
        {error, _} -> fail("Cannot reach the package registry. Check your network and repo_url in rebar.config.")
    end.

%% A registry file is gzipped protobuf: a signed envelope around a package,
%% https://github.com/hexpm/specifications/blob/main/registry-v2.md
decode(Body, PublicKey, Name) ->
    try
        Envelope = fields(zlib:gunzip(Body)),
        [Payload] = values(1, Envelope), [Signature] = values(2, Envelope),
        [Entry] = public_key:pem_decode(PublicKey),
        true = public_key:verify(Payload, sha512, Signature, public_key:pem_entry_decode(Entry)),
        Package = fields(Payload),
        [Name] = values(2, Package), [~"zev"] = values(3, Package),
        [Version || Release <- values(1, Package), Version <- values(1, fields(Release))]
    catch error:_ -> fail("The package registry response is not signed by repo_public_key in rebar.config. Nothing was changed.") end.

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

varint(<<1:1, Bits:7, Rest/binary>>, Shift, Acc) -> varint(Rest, Shift + 7, Acc bor (Bits bsl Shift));
varint(<<0:1, Bits:7, Rest/binary>>, Shift, Acc) -> {Acc bor (Bits bsl Shift), Rest}.

fail(Message) -> throw({cli_error, lists:flatten(Message)}).
