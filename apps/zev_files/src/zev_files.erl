%% Independent startup-only discovery for explicitly public/template directories.
-module(zev_files).
-moduledoc """
Discovers regular files for startup loading of explicit template/public roots.
Deterministic inventory; skips descendant symlinks/special files. Hidden names
require exact relative directory exceptions. Root/ancestors are trusted caller
configuration; the root may resolve through a symlink.
""".
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([scan/1, scan/2]).

-doc """
Scans recursively with hidden entries excluded. Equivalent to `scan(Directory, #{})`.
""".
scan(Directory) -> scan(Directory, #{}).

%% Exceptions are explicit relative directory paths, never hidden files.
-doc """
Returns sorted `{RelativeNameBinary, FullPathCharlist}` regular-file pairs.
`Directory` is a Unicode filename; relative names use `/`.

Sole option: `hidden_directories`, default `[]`, listing exact relative binary
paths such as `~".well-known"`. Enables hidden-directory traversal, never hidden
files; nested hidden directories need separate exceptions. Skips descendant
symlinks, devices, and FIFOs. Missing roots return `[]`.

Errors: `{directory_error, Path, FileReason}` for directory reads,
`{file_error, Path, FileReason}` for entry inspection. Unknown keys/invalid
exception lists fail a match.
""".
scan(Directory, Options) ->
    [] = maps:keys(maps:without([hidden_directories], Options)),
    Hidden = maps:get(hidden_directories, Options, []),
    true = is_list(Hidden) andalso lists:all(fun is_binary/1, Hidden),
    Root = unicode:characters_to_list(Directory),
    case file:list_dir(Root) of
        {ok, Entries} -> lists:sort(walk(Root, [], Entries, Hidden));
        {error, enoent} -> [];
        {error, Reason} -> error({directory_error, Root, Reason})
    end.

walk(Root, Parents, Entries, Hidden) ->
    lists:flatmap(fun(Name) ->
        Parts = Parents ++ [Name],
        Relative = unicode:characters_to_binary(lists:join("/", Parts)),
        IsHidden = hd(Name) =:= $.,
        case IsHidden andalso not lists:member(Relative, Hidden) of
            true -> [];
            false -> entry(Root, Parts, Relative, IsHidden, Hidden)
        end
    end, Entries).

entry(Root, Parts, Relative, IsHidden, Hidden) ->
    Path = filename:join([Root | Parts]),
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular}} when not IsHidden -> [{Relative, Path}];
        {ok, #file_info{type = directory}} ->
            case file:list_dir(Path) of
                {ok, Children} -> walk(Root, Parts, Children, Hidden);
                {error, Reason} -> error({directory_error, Path, Reason})
            end;
        {ok, _} -> []; %% Never traverse symlinks or read devices/FIFOs.
        {error, Reason} -> error({file_error, Path, Reason})
    end.
