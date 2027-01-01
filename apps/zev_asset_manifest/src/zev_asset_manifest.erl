%% Optional manifest validation and URL lookup; serving and processing are adapters.
-module(zev_asset_manifest).
-moduledoc """
Validates asset manifests and resolves aliases to versioned URLs.

`create/2` constructs from aliases/file hashes; `decode/1` loads version-one JSON.
Sorted entries/metadata determine the SHA-256 build ID. `url/3` and `urls/2` join
validated base, build ID, and path; `verify/2` checks exact inventory/bytes.

Compilation, serving, upload, publication, and removing old builds belong to
adapters. Validation raises `{invalid_asset_manifest, Reason}`; unknown aliases
raise `{unknown_asset, Alias}`.
""".
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([decode/1, encode/1, create/2, build/1, entries/1, files/1,
         url/3, urls/2, validate_base/1, verify/2]).
-export_type([manifest/0]).

-doc "Binary entry aliases mapped to relative file paths in the manifest file index.".
-type entry_index() :: #{binary() => binary()}.
-doc "Relative file paths mapped to lowercase SHA-256 hexadecimal hashes and byte counts.".
-type file_index() :: #{binary() => #{sha256 := binary(), bytes := non_neg_integer()}}.
-doc """
Opaque validated version-one manifest with deterministic build ID.
Use constructors/accessors; map layout is not public.
""".
-opaque manifest() :: #{version := 1, build := binary(), entries := entry_index(),
                        files := file_index()}.

-define(MAX_INPUT, 1048576).
-define(MAX_FILES, 4096).
-define(MAX_ENTRIES, 256).

-doc """
Decodes validated version-one JSON, limited to 1048576 bytes.

Exact fields: `version` (1), `build`, `entries`, `files`; file objects have exactly
`sha256`/`bytes`. Build must match the computed ID. Duplicate fields/trailing
non-whitespace are rejected. Entry/file validation: `create/2`.

Raises `{invalid_asset_manifest, Reason}`; JSON reasons include `expected_binary`,
`input_limit`, `expected_object`, `invalid_json`, `trailing_json`, `{duplicate_field, Key}`,
`invalid_fields`, `unsupported_version`, `build_mismatch`.
""".
-spec decode(binary()) -> manifest().
decode(Binary) when is_binary(Binary), byte_size(Binary) =< ?MAX_INPUT ->
    try
        %% Default JSON decoding discards duplicate keys before validation.
        json:decode(Binary, ok, #{
            object_start => fun(_) -> #{} end,
            object_push => fun(Key, Value, Acc) ->
                require(not maps:is_key(Key, Acc), {duplicate_field, Key}),
                Acc#{Key => Value}
            end,
            object_finish => fun(Acc, Old) -> {Acc, Old} end})
    of {Raw, _, Rest} ->
        require(re:run(Rest, ~B"^[ \t\r\n]*\z", [{capture, none}]) =:= match, trailing_json),
        fields(Raw, [~"version", ~"build", ~"entries", ~"files"]),
        require(maps:get(~"version", Raw) =:= 1, unsupported_version),
        Index = maps:get(~"files", Raw),
        require(is_map(Index), expected_files_map),
        Files = maps:map(fun(_, Metadata) ->
            fields(Metadata, [~"sha256", ~"bytes"]),
            #{sha256 => maps:get(~"sha256", Metadata), bytes => maps:get(~"bytes", Metadata)}
        end, Index),
        Manifest = create(maps:get(~"entries", Raw), Files),
        require(maps:get(~"build", Raw) =:= build(Manifest), build_mismatch),
        Manifest
    catch
        error:unexpected_end -> invalid(invalid_json);
        error:{invalid_byte, _} -> invalid(invalid_json);
        error:{unexpected_sequence, _} -> invalid(invalid_json)
    end;
decode(Binary) when is_binary(Binary) -> invalid(input_limit);
decode(_) -> invalid(expected_binary).

-doc """
Encodes JSON, revalidating entries/files via `create/2` and limiting output to
1048576 bytes. Inconsistent build data raises
`{invalid_asset_manifest, build_mismatch}`; other validation errors follow `create/2`.
""".
-spec encode(manifest()) -> binary().
encode(Manifest) ->
    Checked = create(entries(Manifest), files(Manifest)),
    require(build(Checked) =:= build(Manifest), build_mismatch),
    Binary = iolist_to_binary(json:encode(#{
        ~"version" => 1, ~"build" => build(Checked), ~"entries" => entries(Checked),
        ~"files" => maps:map(fun(_, #{sha256 := Hash, bytes := Size}) ->
            #{~"sha256" => Hash, ~"bytes" => Size}
        end, files(Checked))})),
    require(byte_size(Binary) =< ?MAX_INPUT, input_limit),
    Binary.

-doc """
Constructs a manifest and deterministic build ID from alias/file maps.

- `Entries`: binary aliases mapped to paths in `Files`. Aliases start with a
  lowercase ASCII letter; remaining characters are lowercase letters, digits,
  or underscores.
- `Files`: relative binary paths mapped to exactly `#{sha256 => Hash, bytes => Size}`.
  Segments start with ASCII letter/digit/underscore/hyphen; remaining characters
  may include dots. Rejects empty/dot-leading segments, absolute paths, and
  backslashes. Hashes: 64 lowercase hexadecimal bytes. Sizes: integers 0..9007199254740991.

Allows empty maps; limits: 256 aliases, 4096 files, 1048576 encoded bytes.
SHA-256 of canonical sorted version/alias/file JSON determines the build ID,
independent of map order.

Raises `{invalid_asset_manifest, Reason}`. Reasons: `expected_entries_map`,
`expected_files_map`, `entry_limit`, `file_limit`, `input_limit`, `expected_object`,
`invalid_fields`, `{invalid_path, Path}`, `{invalid_hash, Path}`,
`{invalid_bytes, Path}`, `{invalid_alias, Alias}`, `{missing_entry_target, Alias}`.
""".
-spec create(entry_index(), file_index()) -> manifest().
create(Entries, Files) ->
    require(is_map(Entries), expected_entries_map),
    require(is_map(Files), expected_files_map),
    require(map_size(Entries) =< ?MAX_ENTRIES, entry_limit),
    require(map_size(Files) =< ?MAX_FILES, file_limit),
    maps:foreach(fun(Path, Meta) ->
        require(safe_path(Path), {invalid_path, Path}),
        fields(Meta, [sha256, bytes]),
        #{sha256 := Hash, bytes := Size} = Meta,
        require(is_binary(Hash) andalso byte_size(Hash) =:= 64 andalso
            re:run(Hash, ~B"^[0-9a-f]{64}\z", [{capture, none}]) =:= match, {invalid_hash, Path}),
        %% Counts must also be represented exactly by the selected JS processor.
        require(is_integer(Size) andalso Size >= 0 andalso Size =< 9007199254740991,
            {invalid_bytes, Path})
    end, Files),
    maps:foreach(fun(Alias, Target) ->
        require(is_binary(Alias) andalso
            re:run(Alias, ~B"^[a-z][a-z0-9_]*\z", [{capture, none}]) =:= match, {invalid_alias, Alias}),
        require(is_binary(Target) andalso maps:is_key(Target, Files), {missing_entry_target, Alias})
    end, Entries),
    Canonical = [1, [[Alias, Target] || {Alias, Target} <- lists:sort(maps:to_list(Entries))],
        [[Path, maps:get(sha256, Meta), maps:get(bytes, Meta)] ||
            {Path, Meta} <- lists:sort(maps:to_list(Files))]],
    Build = hash(iolist_to_binary(json:encode(Canonical))),
    Manifest = #{version => 1, build => Build, entries => Entries, files => Files},
    %% Bound constructors as well as the decoder, without recursive encode/1.
    require(iolist_size(json:encode(Manifest)) =< ?MAX_INPUT, input_limit),
    Manifest.

-doc """
Returns the deterministic build ID as a 64-byte lowercase SHA-256 hexadecimal binary.
""".
-spec build(manifest()) -> binary().
build(#{build := Build}) -> Build.
-doc """
Returns the binary alias-to-file-path map.
""".
-spec entries(manifest()) -> entry_index().
entries(#{entries := Entries}) -> Entries.
-doc """
Returns the file index: relative binary paths mapped to `sha256` hashes and `bytes` sizes.
""".
-spec files(manifest()) -> file_index().
files(#{files := Files}) -> Files.

-doc """
Joins validated `Base`, build ID, and an entry alias's relative path with `/`,
without file access. Accepted bases: `validate_base/1`. Errors:
`{unknown_asset, Alias}`, `{invalid_asset_manifest, invalid_base}`.
""".
-spec url(manifest(), binary(), binary()) -> binary().
url(Manifest, Alias, Base) ->
    ok = validate_base(Base),
    case maps:find(Alias, entries(Manifest)) of
        {ok, Path} -> join_url(Base, build(Manifest), Path);
        error -> error({unknown_asset, Alias})
    end.

-doc """
Returns every entry alias mapped to its versioned URL.
Uses the same base validation and URL construction as `url/3`.
""".
-spec urls(manifest(), binary()) -> #{binary() => binary()}.
urls(Manifest, Base) ->
    ok = validate_base(Base),
    maps:map(fun(_, Path) -> join_url(Base, build(Manifest), Path) end, entries(Manifest)).

join_url(Base, Build, Path) ->
    Prefix = case binary:last(Base) of
        $/ -> binary:part(Base, 0, byte_size(Base) - 1);
        _ -> Base
    end,
    <<Prefix/binary, "/", Build/binary, "/", Path/binary>>.

-doc """
Validates an asset base; returns `ok`, or raises
`{invalid_asset_manifest, invalid_base}`.

Accepts rooted paths, HTTPS URLs, or HTTP URLs hosted on `localhost` (case-insensitive), `::1`, or
`127.0.0.0/8`. Explicit ports: 1..65535. Only printable ASCII; no credentials,
queries, or fragments. Paths follow `create/2`'s segment rules, also allowing
empty paths and `/`. Rejects general trailing slashes, percent escapes,
protocol-relative URLs, and backslashes.
""".
-spec validate_base(binary()) -> ok.
validate_base(Base) when is_binary(Base), byte_size(Base) > 0 ->
    require(re:run(Base, ~B"^[\x21-\x7e]+\z", [{capture, none}]) =:= match, invalid_base),
    case Base of
        <<"/", _/binary>> ->
            require(base_path(Base), invalid_base);
        _ ->
            Parts = uri_string:parse(Base),
            require(is_map(Parts), invalid_base),
            require(maps:keys(maps:without([scheme, host, port, path], Parts)) =:= [], invalid_base),
            Host = maps:get(host, Parts, <<>>),
            Scheme = maps:get(scheme, Parts, <<>>),
            require(valid_host(Host), invalid_base),
            require(Scheme =:= ~"https" orelse (Scheme =:= ~"http" andalso loopback(string:lowercase(Host))), invalid_base),
            Port = maps:get(port, Parts, 443),
            require(is_integer(Port) andalso Port > 0 andalso Port =< 65535, invalid_base),
            require(base_path(maps:get(path, Parts, <<>>)), invalid_base)
    end,
    ok;
validate_base(_) -> invalid(invalid_base).

base_path(<<>>) -> true;
base_path(~"/") -> true;
base_path(<<"/", Path/binary>>) -> safe_path(Path);
base_path(_) -> false.

valid_host(Host) when is_binary(Host), byte_size(Host) > 0 ->
    case inet:parse_ipv6_address(binary_to_list(Host)) of
        {ok, _} -> true;
        _ -> re:run(Host, ~B"^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?\z", [{capture, none}]) =:= match
            andalso not lists:member(<<>>, binary:split(Host, ~".", [global]))
    end;
valid_host(_) -> false.

loopback(~"localhost") -> true;
loopback(~"::1") -> true;
loopback(Host) ->
    case inet:parse_ipv4_address(binary_to_list(Host)) of
        {ok, {127, _, _, _}} -> true;
        _ -> false
    end.

safe_path(Path) when is_binary(Path), byte_size(Path) > 0 ->
    re:run(Path, ~B"^[A-Za-z0-9_-][A-Za-z0-9_.-]*(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*\z",
        [{capture, none}]) =:= match;
safe_path(_) -> false.

%% Ancestors of the supplied directory belong to the caller's trusted filesystem
%% configuration. Its root and descendants must be real directories/files, with
%% no symlinks, and stay unchanged during verification. The serving adapter also
%% compares the bodies it actually loads into its snapshot.
-doc """
Checks the exact set of files, file sizes, and SHA-256 digests. Returns `ok`.
Empty directories are allowed. Files are read in bounded chunks.
Includes every indexed file, even without an entry alias. Root must be a real directory;
descendants must be real directories/regular files, without symlinks or special
files. Ancestors are trusted; the tree must remain unchanged during verification.
Serving adapters must also verify bytes actually loaded into snapshots.

This is an integrity check, so a file the manifest does not list fails it with
`{unexpected_file, RelativePath}`. Hidden files count: a `.DS_Store` that macOS
Finder leaves behind, or a `.git` directory, must be removed before verifying.
The first unexpected file ends the check; a listed file that is absent is
`inventory_mismatch`.

Raises `{invalid_asset_manifest, Reason}`. Reasons include `inventory_mismatch`,
`{not_directory, Path}`, `{unsupported_file, RelativePath}`,
`{unexpected_file, RelativePath}`, `{size_mismatch, RelativePath}`,
`{hash_mismatch, RelativePath}`, `{file_error, Path, FileReason}`.
""".
-spec verify(manifest(), file:filename_all()) -> ok.
verify(Manifest, Directory) ->
    Index = files(Manifest),
    Root = filename:absname(Directory),
    regular_directory(Root),
    Found = maps:from_list(inventory(Root, <<>>, Index)),
    require(lists:sort(maps:keys(Found)) =:= lists:sort(maps:keys(Index)), inventory_mismatch),
    maps:foreach(fun(Path, #{sha256 := Expected, bytes := Size}) ->
        Full = filename:join(Root, Path),
        require(maps:get(Path, Found) =:= Size, {size_mismatch, Path}),
        case file:open(Full, [read, raw, binary]) of
            {ok, File} ->
                try
                    Digest = file_hash(File, Path, Size, crypto:hash_init(sha256)),
                    require(Digest =:= Expected, {hash_mismatch, Path})
                after file:close(File) end;
            {error, Reason} -> invalid({file_error, Path, Reason})
        end
    end, Index),
    ok.

file_hash(File, Path, Left, State) ->
    case file:read(File, 65536) of
        {ok, Chunk} ->
            require(byte_size(Chunk) =< Left, {size_mismatch, Path}),
            file_hash(File, Path, Left - byte_size(Chunk), crypto:hash_update(State, Chunk));
        eof ->
            require(Left =:= 0, {size_mismatch, Path}),
            binary:encode_hex(crypto:hash_final(State), lowercase);
        {error, Reason} -> invalid({file_error, Path, Reason})
    end.

regular_directory(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = directory}} -> ok;
        {ok, _} -> invalid({not_directory, Path});
        {error, Reason} -> invalid({file_error, Path, Reason})
    end.

%% The first entry the manifest does not list ends the walk, before the rest of
%% a tree far larger than the manifest is examined. A manifest cannot list a
%% hidden name, which makes `.DS_Store` or `.git` unexpected like any other.
inventory(Root, Parent, Index) ->
    Directory = filename:join(Root, Parent),
    case file:list_dir_all(Directory) of
        {ok, Names} -> lists:flatmap(fun(RawName) ->
            Name = case RawName of
                N when is_binary(N) -> N;
                N -> unicode:characters_to_binary(N)
            end,
            Path = case Parent of <<>> -> Name; _ -> <<Parent/binary, "/", Name/binary>> end,
            Full = filename:join(Root, Path),
            case file:read_link_info(Full) of
                {ok, #file_info{type = regular, size = Size}} ->
                    require(maps:is_key(Path, Index), {unexpected_file, Path}),
                    [{Path, Size}];
                {ok, #file_info{type = directory}} ->
                    require(safe_path(Path), {unexpected_file, Path}),
                    inventory(Root, Path, Index);
                {ok, _} -> invalid({unsupported_file, Path});
                {error, Reason} -> invalid({file_error, Path, Reason})
            end
        end, Names);
        {error, Reason} -> invalid({file_error, Directory, Reason})
    end.

fields(Map, Expected) ->
    require(is_map(Map), expected_object),
    require(lists:sort(maps:keys(Map)) =:= lists:sort(Expected), invalid_fields).

hash(Body) -> binary:encode_hex(crypto:hash(sha256, Body), lowercase).
require(true, _) -> ok;
require(false, Reason) -> invalid(Reason).
invalid(Reason) -> error({invalid_asset_manifest, Reason}).
