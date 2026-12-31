%% Build Hex packages and a signed static registry from a framework checkout.
%% The same checkout and key always produce the same bytes, so a retry is safe.
-module(zev_tool_packages).
-export([build/1, add/2, index/2, public_key/1]).

-define(REPOSITORY, ~"zev").

%% Only tracked files are packaged; tests stay in the repository. Every package
%% carries the one LICENSE from the repository root.
build(Root) ->
    #{status := 0, stdout := Output} = zev_tool_process:capture(["git", "ls-files", "-z", "--", "apps"],
        #{cwd => Root, env => []}, 60000),
    Files = maps:groups_from_list(fun([Name | _]) -> Name end, fun([_ | Path]) -> filename:join(Path) end,
        [Parts || Path <- binary:split(Output, <<0>>, [global, trim_all]),
            [~"apps" | Parts] <- [filename:split(Path)], length(Parts) > 1, lists:nth(2, Parts) =/= ~"test"]),
    Names = lists:sort(maps:keys(Files)),
    [package(Root, filename:join([Root, "apps", Name]), Name, lists:sort(maps:get(Name, Files)), Names) || Name <- Names].

package(Root, Directory, Name, Files, Names) ->
    {ok, Config} = file:consult(filename:join(Directory, "rebar.config")),
    {ok, [{application, App, Properties}]} = file:consult(filename:join([Directory, "src", <<Name/binary, ".app.src">>])),
    Name = atom_to_binary(App),
    Version = unicode:characters_to_binary(proplists:get_value(vsn, Properties)),
    Metadata = #{~"name" => Name, ~"app" => Name, ~"version" => Version,
        ~"description" => unicode:characters_to_binary(proplists:get_value(description, Properties)),
        ~"licenses" => [~"BSD-3-Clause"], ~"links" => #{~"GitHub" => ~"https://github.com/hegyessy/zev"},
        ~"build_tools" => [~"rebar3"], ~"files" => lists:sort([~"LICENSE" | Files]),
        ~"requirements" => maps:from_list([requirement(Name, D, Names) || D <- proplists:get_value(deps, Config, [])])},
    {ok, #{tarball := Tarball}} = hex_tarball:create(Metadata,
        [{"LICENSE", zev_tool_files:read(filename:join(Root, "LICENSE"))} | [s(File) || File <- Files]],
        (hex_core:default_config())#{tarball_files_root => s(Directory)}),
    #{name => Name, version => Version, tarball => Tarball}.

%% A package can depend only on other packages, never on Git or a local path.
requirement(Package, {Dependency, Requirement}, Names) when is_list(Requirement) ->
    Name = atom_to_binary(Dependency),
    case Name of
        <<"zev", _/binary>> -> require(lists:member(Name, Names), [Package, " depends on the unknown package ", Name]);
        _ -> ok
    end,
    {Name, #{~"app" => Name, ~"optional" => false, ~"requirement" => list_to_binary(Requirement)}};
requirement(Package, Dependency, _) ->
    fail([Package, " needs a version requirement for ", io_lib:format("~tp", [Dependency])]).

%% Published bytes are immutable: apps lock their checksums.
add(Directory, Packages) ->
    Files = [{filename:join([Directory, "tarballs", <<Name/binary, "-", Version/binary, ".tar">>]), Tarball} ||
        #{name := Name, version := Version, tarball := Tarball} <- Packages],
    [case file:read_file(Path) of
        {error, enoent} -> ok;
        {ok, Tarball} -> ok;
        {ok, _} -> fail([filename:basename(Path), " is already published with different contents. Release a new version."])
    end || {Path, Tarball} <- Files],
    [ok = zev_tool_files:write(Path, Tarball) || {Path, Tarball} <- Files],
    ok.

%% Rebuild every index file from the tarballs, which are the source of truth.
index(Directory, PrivateKey) ->
    Releases = [release(Path) || Path <- filelib:wildcard(s(filename:join([Directory, "tarballs", "*.tar"])))],
    Packages = [{Name, lists:sort(fun(A, B) -> key(A) =< key(B) end, Versions)} ||
        {Name, Versions} <- lists:sort(maps:to_list(maps:groups_from_list(
            fun({Name, _}) -> Name end, fun({_, Release}) -> Release end, Releases)))],
    Write = fun(Path, Bytes) -> ok = zev_tool_files:write(filename:join(Directory, Path), Bytes) end,
    [Write(filename:join("packages", Name), hex_registry:build_package(
        #{repository => ?REPOSITORY, name => Name, releases => Versions}, PrivateKey)) || {Name, Versions} <- Packages],
    Write("names", hex_registry:build_names(
        #{repository => ?REPOSITORY, packages => [#{name => Name} || {Name, _} <- Packages]}, PrivateKey)),
    Write("versions", hex_registry:build_versions(#{repository => ?REPOSITORY, packages =>
        [#{name => Name, versions => [V || #{version := V} <- Versions], retired => []} || {Name, Versions} <- Packages]},
        PrivateKey)),
    Write("public_key", public_key(PrivateKey)).

release(Path) ->
    {ok, #{inner_checksum := Inner, outer_checksum := Outer, metadata := #{~"name" := Name, ~"version" := Version,
        ~"requirements" := Requirements}}} = hex_tarball:unpack(zev_tool_files:read(Path), memory),
    require(filename:basename(Path) =:= s([Name, "-", Version, ".tar"]), [Path, " does not match its package name and version"]),
    {Name, #{version => Version, inner_checksum => Inner, outer_checksum => Outer, dependencies =>
        [#{package => Package, requirement => Requirement} ||
            {Package, #{~"requirement" := Requirement}} <- lists:sort(maps:to_list(Requirements))]}}.
key(#{version := Version}) -> zev_release_files:version_key(Version).

public_key(PrivateKey) ->
    [Entry] = public_key:pem_decode(PrivateKey),
    Key = public_key:pem_entry_decode(Entry),
    public_key:pem_encode([public_key:pem_entry_encode('RSAPublicKey',
        {'RSAPublicKey', element(3, Key), element(4, Key)})]).

s(Text) -> unicode:characters_to_list(Text).
require(true, _) -> ok; require(false, Message) -> fail(Message).
fail(Message) -> error({release, unicode:characters_to_binary(Message)}).
