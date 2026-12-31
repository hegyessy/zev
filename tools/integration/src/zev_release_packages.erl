%% Publish a release's packages to the registry repository, then wait until the
%% registry serves them. Rerunning an interrupted publication completes it.
-module(zev_release_packages).
-export([check/1, publish/3, verify/2]).

-define(REGISTRY, "hegyessy/zev-registry").

%% New apps trust the key in this checkout, so it must match the signing key.
check(Root) -> _ = signing(Root), ok.

signing(Root) ->
    Path = case os:getenv("ZEV_REGISTRY_KEY") of
        false -> filename:join(os:getenv("HOME"), ".config/zev/registry_private_key.pem");
        Value -> Value
    end,
    Key = case file:read_file(Path) of
        {ok, Bytes} -> Bytes;
        {error, _} -> fail(["Cannot read the registry signing key at ", Path, ". Restore it from its backup; never create a new one."])
    end,
    #{repo_url := Url, repo_public_key := Public} = repository(Root),
    require(same_key(zev_tool_packages:public_key(Key), Public), "The signing key does not match the public key given to new apps"),
    {Key, Url}.

repository(Root) ->
    {ok, Terms} = file:consult(filename:join(Root, "apps/zev_cli/priv/templates/registry.config.tpl")),
    [#{name := ~"zev"} = Repository] = proplists:get_value(repos, proplists:get_value(hex, Terms)),
    Repository.

%% rebar3 checks downloads against the signed index. This check ties the
%% published packages to the source in this checkout.
verify(C, Root) ->
    #{repo_url := Url} = repository(Root),
    [require(fetch(C, unicode:characters_to_list([Url, "/", tarball(Package)])) =:= Tarball,
        ["The registry does not serve this checkout's ", Name, " ", Version]) ||
        #{name := Name, version := Version, tarball := Tarball} = Package <- zev_tool_packages:build(Root)],
    ok.

tarball(#{name := Name, version := Version}) -> filename:join("tarballs", <<Name/binary, "-", Version/binary, ".tar">>).

publish(C, Root, Version) ->
    {Key, Url} = signing(Root),
    Packages = zev_tool_packages:build(Root),
    [require(V =:= Version, [Name, " has version ", V, "; expected ", Version]) || #{name := Name, version := V} <- Packages],
    zev_release:checkout(C, ?REGISTRY, "main", fun(Registry) ->
        Path = unicode:characters_to_list(maps:get(path, uri_string:parse(Url))),
        Directory = filename:join([Registry, "public", string:trim(Path, both, "/")]),
        require(same_key(zev_tool_files:read(filename:join(Directory, "public_key")), zev_tool_packages:public_key(Key)),
            "The registry repository uses a different signing key"),
        ok = zev_tool_packages:add(Directory, Packages),
        ok = zev_tool_packages:index(Directory, Key),
        case zev_release:commit_paths(C, Registry, ["public"], ["feature: publish Ze'ev ", Version]) of
            true -> zev_release:git(C, Registry, ["push", "origin", "HEAD:refs/heads/main"]);
            false -> ok
        end,
        Files = lists:append([[tarball(Package), filename:join("packages", Name)] || #{name := Name} = Package <- Packages]),
        Deadline = erlang:monotonic_time(second) + maps:get(registry_timeout, C, 900),
        [await(C, Url, File, zev_tool_files:read(filename:join(Directory, File)), Deadline) || File <- Files],
        length(Packages)
    end).

same_key(A, B) -> decoded(A) =:= decoded(B).
decoded(Pem) -> [Entry] = public_key:pem_decode(Pem), public_key:pem_entry_decode(Entry).

await(C, Url, File, Expected, Deadline) ->
    case fetch(C, unicode:characters_to_list([Url, "/", File])) of
        Expected -> ok;
        _ ->
            require(erlang:monotonic_time(second) < Deadline, ["The registry does not serve ", File,
                " yet. Check its latest deploy on Render, then repeat this command."]),
            timer:sleep(maps:get(registry_interval, C, 5000)), await(C, Url, File, Expected, Deadline)
    end.
fetch(#{fetch := Fun}, Url) -> Fun(Url);
fetch(_, Url) ->
    {ok, _} = application:ensure_all_started([inets, ssl]),
    case httpc:request(get, {Url, []}, [{timeout, 30000}, {ssl, httpc:ssl_verify_host_options(true)}], [{body_format, binary}]) of
        {ok, {{_, 200, _}, _, Body}} -> Body;
        _ -> unavailable
    end.

require(true, _) -> ok; require(false, Message) -> fail(Message).
fail(Message) -> error({release, unicode:characters_to_binary(Message)}).
