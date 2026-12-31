%% Independent apps install packages from a signed registry, as users do.
%% Before a release it is a local one, built from a disposable checkout whose
%% app templates carry a local address and a throwaway key.
-module(zev_tool_registry).
-include_lib("inets/include/httpd.hrl").
-export([fixture/4, publish/1, source/3, entry/2, do/1]).

fixture(Root, Work, Published, Env) ->
    Cache = filename:join(Work, "package cache"),
    ok = cache(Root, Cache),
    Isolated = lists:keystore("REBAR_CACHE_DIR", 1, Env, {"REBAR_CACHE_DIR", Cache}),
    case Published of
        true -> ok = zev_release_packages:verify(#{}, Root), Isolated;
        false ->
            Checkout = filename:join(Work, "repository"),
            ok = local(Root, Checkout, Isolated),
            lists:keystore("ZEV_TEST_CHECKOUT", 1, Isolated, {"ZEV_TEST_CHECKOUT", Checkout})
    end.

%% Candidate packages reuse a published version number, so they need their own
%% cache. Packages from hex.pm never change and can share the checkout's cache.
cache(Root, Cache) ->
    Shared = filename:join(Root, ".rebar3/hex/hexpm"),
    ok = filelib:ensure_path(Shared),
    ok = filelib:ensure_path(filename:join(Cache, "hex")),
    file:make_symlink(Shared, filename:join(Cache, "hex/hexpm")).

local(Root, Checkout, Env) ->
    ok = zev_tool_git:snapshot(Root, Checkout, Env),
    Directory = directory(Checkout),
    ok = filelib:ensure_path(Directory),
    Private = public_key:generate_key({rsa, 2048, 65537}),
    Key = public_key:pem_encode([public_key:pem_entry_encode('RSAPrivateKey', Private)]),
    ok = zev_tool_files:write(key(Checkout), Key),
    Url = "http://127.0.0.1:" ++ integer_to_list(serve(Directory)),
    ok = zev_tool_files:write(template(Checkout), io_lib:format("~tp.~n", [{hex, [{repos, [#{name => ~"zev",
        repo_url => list_to_binary(Url), repo_public_key => zev_tool_packages:public_key(Key)}]}]}])),
    zev_tool_git:commit(Checkout, Env, "Unpublished distribution fixture"),
    publish(Checkout).

%% Publish the checkout's current version next to any earlier ones.
publish(Checkout) ->
    Directory = directory(Checkout),
    ok = zev_tool_packages:add(Directory, zev_tool_packages:build(Checkout)),
    ok = zev_tool_packages:index(Directory, zev_tool_files:read(key(Checkout))).

%% The server lives as long as the test VM, which owns every check using it.
serve(Directory) ->
    {ok, _} = application:ensure_all_started(inets),
    {ok, Server} = inets:start(httpd, [{port, 0}, {bind_address, {127, 0, 0, 1}}, {server_name, "127.0.0.1"},
        {server_root, Directory}, {document_root, Directory}, {modules, [?MODULE]}]),
    [{port, Port}] = httpd:info(Server, [port]),
    Port.

%% OTP's mod_get cannot serve a directory whose name contains spaces. rebar3
%% keeps a download only when the response has an ETag.
do(#mod{method = "GET", request_uri = "/" ++ Path, config_db = Config}) ->
    [{document_root, Directory}] = ets:lookup(Config, document_root),
    Relative = filelib:safe_relative_path(uri_string:percent_decode(Path), Directory),
    {Status, Body} = case Relative =/= unsafe andalso file:read_file(filename:join(Directory, Relative)) of
        {ok, Bytes} -> {200, Bytes};
        _ -> {404, <<>>}
    end,
    Tag = binary_to_list(binary:encode_hex(crypto:hash(sha256, Body))),
    Head = [{code, Status}, {content_type, "application/octet-stream"}, {etag, "\"" ++ Tag ++ "\""},
        {content_length, integer_to_list(byte_size(Body))}],
    {proceed, [{response, {response, Head, [Body]}}]}.

%% Apps must come from the checkout that knows the registry they install from.
source(Root, Env, Path) ->
    filename:join(proplists:get_value("ZEV_TEST_CHECKOUT", Env, Root), Path).

%% The registry entry a hand-written rebar.config needs beside its deps.
entry(Root, Env) -> zev_tool_files:read(template(source(Root, Env, ""))).

template(Checkout) -> filename:join(Checkout, "apps/zev_cli/priv/templates/registry.config.tpl").
directory(Checkout) -> filename:join(filename:dirname(Checkout), "registry").
key(Checkout) -> filename:join(filename:dirname(Checkout), "registry key.pem").
