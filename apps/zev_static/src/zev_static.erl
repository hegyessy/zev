%% Explicit inputs and an ordinary rendering function; no server or application lifecycle.
-module(zev_static).
-moduledoc """
Exports explicit pages/assets to a static directory using an ordinary render
function, without server or OTP application lifecycle.

Pages become directory `index.html` files; assets retain paths. Rewrites local
HTML links to a public prefix and validates destinations/anchors before replacing
an export. Assets named `.html` or `.htm` are rewritten and checked like pages;
other assets are written as rendered. Only listed inputs render. Writes
`.nojekyll` and `zev-static.json`, recording source paths, public URLs, and
relative files. Inspect with `manifest/1`; check links with `validate/1`.
""".
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([export/3, export/4, validate/1, manifest/1]).
-export_type([entry/0, renderer/0]).
-doc """
Concrete binary ASCII source path beginning with `/`; no route parameters or
percent escapes. Segments start with a letter, digit, underscore, `@`, or hyphen;
subsequent characters may include dots. Pages map to directory `index.html`
and may end in `/`; assets cannot end in `/`. Assets allow `/.well-known/`.
""".
-type entry() :: {page | asset, binary()}.
-doc """
Receives a declared source path; returns complete page HTML or arbitrary asset
bytes as iodata. Exceptions propagate and prevent publication of the staged export.
""".
-type renderer() :: fun((binary()) -> iodata()).

-doc """
Exports pages and assets without a public URL prefix.
Equivalent to `export(Directory, Entries, Render, #{})`.
""".
-spec export(file:filename_all(), [entry()], renderer()) -> map().
export(Directory, Entries, Render) -> export(Directory, Entries, Render, #{}).

-doc """
Builds, validates, and publishes an export; returns its manifest.

Sole option: binary router `prefix`, default `<<>>`. For example, `~"/project"`
changes URLs without changing files. Manifest fields: `format => ~"zev-static-v1"`,
`prefix`, `pages`, `assets`; entries contain binary `source`, `url`, `file`.

Calls `Render(SourcePath)` for every entry. Local HTML links must target listed
entries; queries/fragments survive, external URLs remain unchanged. A link that
names a scheme or starts with `//` is external and is never parsed, so an address
browsers accept, such as a Google Fonts URL containing `|`, passes through as
written. Every other link is local: bytes a URI cannot contain, such as a space
or a non-ASCII letter, are percent-encoded before lookup, and a link that still
cannot be read raises `{unsupported_export_link, Source, Link}`. A percent-encoded
link names the entry it decodes to, once: `/assets/icon%402x.png` reaches
`{asset, ~"/assets/icon@2x.png"}`, exactly as `validate/1` reads it. Rewrites and
inspects `href`, `src`, `poster`, `action`, `formaction`, `cite`, `xlink:href` and
`object` elements’ `data` in pages and in assets named `.html`
or `.htm`, such as `{asset, ~"/404.html"}`. CSS `url(...)` destinations are checked
but not rewritten. Other syntax such as meta refresh, quoted CSS imports and
bare strings in `image-set()` is outside the scanner. Base/style elements
and `srcset`/`imagesrcset`/`style` attributes raise
`{unsupported_export_element, Source, Tag}` or
`{unsupported_export_attribute, Source, Name}` during validation, and a repeated
`id` raises `{duplicate_html_id, Source, Id}`. There, `Source` is the public URL
of the page at fault, such as `/project/about/`. An HTML asset, such as a
self-contained error page, may use a `style` element or attribute: it is written
as rendered, and `url(...)` inside it is neither rewritten nor checked.

Every entry is `{page, Path}` or `{asset, Path}` with a binary path. Any other
term raises `{invalid_export_entry, Position, Expected}` before anything is
rendered: `Position` counts entries from 1, and `Expected` is
`expected_binary_path`, as for the string in `{page, "/about"}`, or
`expected_page_or_asset`, as for `{pages, ~"/about"}`.

Two entries whose paths differ only in letter case, such as `/About` and
`/about`, raise `{export_path_case_collision, First, Second}` on every operating
system: many hosts and filesystems would store them as one file. A comment,
inline script, or tag too large to scan (about 10 MB) raises
`{export_scan_limit, Source, Reason}`, where `Reason` is the `re:run/3` error,
instead of leaving the links after it unchecked.

The output directory may be absent, empty, or a previous export: a directory
with a readable manifest of the expected format. Replacing an export deletes
every file in it, so any other directory raises
`{not_a_previous_export, AbsolutePath}` and is left untouched; the error never
quotes another tool's manifest. Sibling staging preserves previous output on
rendering/validation failure. Publication moves a previous export aside, then
replaces it. An empty directory is removed only while it is still empty: a file
that arrives during rendering raises `{cannot_replace_export, {error, eexist}}`
and stays. Replacement failure attempts restoration and reports the backup path.
Requires a trusted writable filesystem.

Errors: `{invalid_export_entry, Position, Expected}`,
`{invalid_export_path, Path}`, `{reserved_export_path, Path}`,
`duplicate_export_destination`, `{export_path_case_collision, First, Second}`,
`{invalid_path_prefix, Detail}`, `{unexported_link, Source, Link}`,
`{unsupported_export_link, Source, Link}`, `{export_scan_limit, Source, Reason}`,
`{unsupported_export_element, Source, Tag}`,
`{unsupported_export_attribute, Source, Name}`, `{duplicate_html_id, Source, Id}`,
`{not_an_export_directory, AbsolutePath}` for an output path that is not a
directory, `{not_a_previous_export, AbsolutePath}`,
`{cannot_replace_export, FileResult}`,
`{cannot_publish_export, RenameResult, BackupPath}`. File failures can raise
`{badmatch, {error, FileReason}}`; renderer errors propagate. Unknown option
keys raise `{badmatch, Keys}`. See `validate/1` for link errors.
""".
-spec export(file:filename_all(), [entry()], renderer(), #{prefix => binary()}) -> map().
export(Directory, Entries, Render, Options) ->
    [] = maps:keys(maps:without([prefix], Options)),
    Prefix = maps:get(prefix, Options, <<>>),
    Plan = plan(Entries, Prefix),
    build(Directory, Plan, Render).

build(Directory, Manifest, Render) ->
    Output = filename:absname(unicode:characters_to_list(Directory)),
    Existing = existing(Output),
    Stage = filename:join(filename:dirname(Output),
        ".zev-static-" ++ integer_to_list(erlang:system_time(nanosecond))),
    ok = filelib:ensure_dir(filename:join(Stage, "site/index.html")),
    Site = filename:join(Stage, "site"),
    %% Keep the previous export outside staging, even if restoring it fails.
    Backup = Stage ++ ".previous",
    try
        ok = render(Site, Manifest, Render),
        ok = validate(Site, Manifest),
        ok = publish(Existing, Site, Output, Backup),
        Manifest
    after file:del_dir_r(Stage)
    end.

%% Replacing an export deletes its files, so only a directory this exporter
%% wrote qualifies. Its manifest is the proof; another tool's is never quoted.
existing(Output) ->
    case file:read_link_info(Output) of
        {error, enoent} -> absent;
        {ok, #file_info{type = directory}} ->
            case file:list_dir_all(Output) of
                {ok, []} -> empty;
                _ ->
                    try manifest(Output) of
                        #{format := <<"zev-static-v1">>} -> export;
                        _ -> error({not_a_previous_export, Output})
                    catch error:_ -> error({not_a_previous_export, Output})
                    end
            end;
        _ -> error({not_an_export_directory, Output})
    end.

publish(Existing, Site, Output, Backup) ->
    %% An empty directory is removed, not moved aside: removal fails once it
    %% holds a file, so nothing the exporter did not write is ever deleted.
    Cleared = case Existing of
        empty -> file:del_dir(Output);
        _ -> file:rename(Output, Backup)
    end,
    case Cleared of
        ok -> ok;
        {error, enoent} -> ok;
        Error -> error({cannot_replace_export, Error})
    end,
    case file:rename(Site, Output) of
        ok -> _ = file:del_dir_r(Backup), ok;
        Error2 ->
            _ = case Existing of
                empty -> file:make_dir(Output);
                _ -> file:rename(Backup, Output)
            end,
            error({cannot_publish_export, Error2, Backup})
    end.

plan(Entries, Prefix) ->
    Root = zev_router:path(Prefix, <<"/">>, #{}),
    Prepared = [entry(Entry, Prefix, Position) || {Position, Entry} <- lists:enumerate(Entries)],
    Files = [maps:get(file, E) || {_, E} <- Prepared],
    Sources = [maps:get(source, E) || {_, E} <- Prepared],
    case length(Files) =:= length(lists:usort(Files)) andalso
            length(Sources) =:= length(lists:usort(Sources)) of
        true -> ok;
        false -> error(duplicate_export_destination)
    end,
    %% Many hosts and filesystems store /About and /about as one file.
    _ = lists:foldl(fun({Key, Source}, Seen) ->
        case Seen of
            #{Key := Other} -> error({export_path_case_collision, Other, Source});
            _ -> Seen#{Key => Source}
        end
    end, #{}, [{string:lowercase(Key), Source} ||
        {_, #{source := Source, file := File}} <- Prepared, Key <- [Source, File]]),
    #{format => <<"zev-static-v1">>, prefix => Root,
        pages => [E || {page, E} <- Prepared], assets => [E || {asset, E} <- Prepared]}.

entry({Kind, Path}, Prefix, _) when (Kind =:= page orelse Kind =:= asset), is_binary(Path) ->
    %% Concrete ASCII paths, with neither route parameters nor encoded filenames.
    CheckedPath = case {Kind, Path} of
        {asset, <<"/.well-known/", Rest/binary>>} -> <<"/well-known/", Rest/binary>>;
        _ -> Path
    end,
    case re:run(CheckedPath, <<"^/(?:[A-Za-z0-9_@-][A-Za-z0-9_.@-]*(?:/[A-Za-z0-9_@-][A-Za-z0-9_.@-]*)*/?)?\\z">>,
            [{capture, none}]) of
        match -> ok;
        nomatch -> error({invalid_export_path, Path})
    end,
    case Kind =:= asset andalso binary:last(Path) =:= $/ of
        true -> error({invalid_export_path, Path});
        false -> ok
    end,
    Canonical = case Kind of page -> page_path(Path); asset -> Path end,
    <<"/", Relative/binary>> = Canonical,
    File = case Kind of page -> <<Relative/binary, "index.html">>; asset -> Relative end,
    case File =:= <<>> orelse lists:member(File, [<<"zev-static.json">>, <<".nojekyll">>]) of
        true -> error({reserved_export_path, Path});
        false -> ok
    end,
    {Kind, #{source => Path, url => zev_router:path(Prefix, Canonical, #{}), file => File}};
%% Name a malformed entry by its place in the list, never by its contents.
entry({Kind, _}, _, Position) when Kind =:= page; Kind =:= asset ->
    error({invalid_export_entry, Position, expected_binary_path});
entry(_, _, Position) -> error({invalid_export_entry, Position, expected_page_or_asset}).

page_path(Path) ->
    case binary:last(Path) of $/ -> Path; _ -> <<Path/binary, "/">> end.

render(Directory, #{pages := Pages, assets := Assets} = Manifest, Render) ->
    Mapping = maps:from_list([{maps:get(source, E), maps:get(url, E)} || E <- Pages ++ Assets] ++
        [{page_path(Path), Url} || #{source := Path, url := Url} <- Pages]),
    lists:foreach(fun(#{source := Path, file := File}) ->
        Body = Render(Path),
        write(Directory, File, case html(File) of
            true -> scanned(Path, fun() -> zev_static_html:map_links(iolist_to_binary(Body),
                fun(Value) -> public_link(Path, Value, Mapping) end) end);
            false -> Body
        end)
    end, Pages ++ Assets),
    write(Directory, <<"zev-static.json">>, json:encode(Manifest)),
    write(Directory, <<".nojekyll">>, <<>>).

public_link(_, <<"#", _/binary>> = Value, _) -> Value;
public_link(Source, Value, Mapping) ->
    case local_link(Source, Value) of
        external -> Value;
        #{path := Path} = Parts ->
            %% local_link/2 already decoded the path once.
            case maps:find(Path, Mapping) of
                {ok, Public} -> uri_string:recompose((maps:with([query, fragment], Parts))#{path => Public});
                error -> error({unexported_link, Source, Value})
            end
    end.

%% Rewriting and checking share this one reading of a link, so a destination
%% that passes one passes the other.
local_link(Source, Value) ->
    %% A link naming its own scheme or host is external and need not parse:
    %% browsers accept addresses uri_string rejects, such as `|` in a query.
    case re:run(Value, ~B"^(?:[A-Za-z][A-Za-z0-9+.-]*:|//)", [{capture, none}]) of
        match -> external;
        nomatch ->
            case uri_string:resolve(encoded(Value), <<"https://static.invalid", Source/binary>>) of
                {error, _, _} -> error({unsupported_export_link, Source, Value});
                Resolved ->
                    %% Decoded once, like the published URLs validate/2 looks up.
                    #{path := Path} = Parts = uri_string:parse(Resolved),
                    Parts#{path := link_text(Source, Value, Path)}
            end
    end.

%% Browsers percent-encode the bytes a URI has no character for, such as a
%% space or a non-ASCII letter, so a local link containing them still resolves.
encoded(Value) ->
    << <<(case C > $\s andalso C < 127 andalso not lists:member(C, ~S("<>[\]^`{|})) of
        true -> <<C>>;
        false -> <<$%, (binary:encode_hex(<<C>>))/binary>>
    end)/binary>> || <<C>> <= Value >>.

-doc """
Reads `zev-static.json` into atom-named manifest fields; entries have binary
`source`, `url`, `file`. Does not check files/links. Requires a trusted export
directory. Missing/non-regular manifests, read failures, invalid JSON, and
malformed shapes raise exceptions.
""".
-spec manifest(file:filename_all()) -> map().
manifest(Directory) ->
    Raw = json:decode(read(filename:join(Directory, "zev-static.json"))),
    #{<<"format">> := Format, <<"prefix">> := Prefix, <<"pages">> := Pages,
        <<"assets">> := Assets} = Raw,
    Entry = fun(#{<<"source">> := Source, <<"url">> := Url, <<"file">> := File}) ->
        #{source => Source, url => Url, file => File}
    end,
    #{format => Format, prefix => Prefix, pages => lists:map(Entry, Pages),
        assets => lists:map(Entry, Assets)}.

-doc """
Returns `ok` after checking declared regular files and local HTML/CSS destinations
against a trusted manifest; HTML fragments must match page IDs. Pages and assets
named `.html` or `.htm` are inspected as HTML. External links are not fetched.
See `export/4` for supported HTML attributes. Validation checks file type
for binary assets. It reads HTML and CSS individually and retains links and IDs.

The errors below name the public URL of the file at fault, such as `/project/about/`.
Errors: `{duplicate_html_id, SourceUrl, Id}` for the first `id` a document repeats,
`{unsupported_export_element, SourceUrl, Tag}`,
`{unsupported_export_attribute, SourceUrl, Name}`,
`{missing_export_destination, SourceUrl, Link}`,
`{missing_export_anchor, SourceUrl, Link}`, `{unsupported_export_link, SourceUrl, Link}`
for a local link that cannot be read, such as one with a malformed `%` escape,
`{export_scan_limit, SourceUrl, Reason}`; missing/non-regular files and malformed
manifests also raise exceptions. Checks links, not byte integrity or unrelated files.
""".
-spec validate(file:filename_all()) -> ok.
validate(Directory) -> validate(Directory, manifest(Directory)).

validate(Directory, #{pages := Pages, assets := Assets}) ->
    Entries = Pages ++ Assets,
    %% Hosts serve /icon%402x.png and /icon@2x.png as the same file.
    %% Keep paths and link metadata only. Binary assets need no content scan.
    Files = maps:from_list([{decoded(Url), regular(filename:join(Directory, binary_to_list(File)))} ||
        #{url := Url, file := File} <- Entries]),
    true = map_size(Files) =:= length(Entries),
    Documents = #{Url => inspect_document(Url, maps:get(Url, Files), Kind) ||
        {Kind, Listed} <- [{page, Pages}, {asset, Assets}],
        #{url := Encoded, file := File} <- Listed, html(File),
        Url <- [decoded(Encoded)]},
    maps:foreach(fun(Url, #{links := Links}) ->
        lists:foreach(fun(Link) -> check_link(Url, Link, Files, Documents) end, Links)
    end, Documents),
    lists:foreach(fun(#{url := Url, file := File}) ->
        case filename:extension(File) of
            <<".css">> ->
                Css = read(maps:get(decoded(Url), Files)),
                Pattern = ~B/url\(\s*['"]?([^\s)'"]+)/,
                lists:foreach(fun([_, {At, Size}]) ->
                    check_link(Url, binary:part(Css, At, Size), Files, #{})
                end, scanned(Url, fun() -> zev_static_html:matches(Css, Pattern) end));
            _ -> ok
        end
    end, Assets),
    ok.

inspect_document(Url, Path, Kind) ->
    Body = read(Path),
    #{links := Links, ids := Ids} = scanned(Url, fun() -> zev_static_html:inspect(Body, Kind) end),
    %% Sub-binaries must not retain their complete HTML pages.
    #{links => lists:map(fun binary:copy/1, Links), ids => lists:map(fun binary:copy/1, Ids)}.

check_link(Source, Value, Files, Documents) ->
    case local_link(Source, Value) of
        external -> ok;
        #{path := Path} = Parts ->
            case maps:is_key(Path, Files) of
                true -> ok;
                false -> error({missing_export_destination, Source, Value})
            end,
            case {maps:find(fragment, Parts), maps:find(Path, Documents)} of
                {{ok, Fragment}, {ok, #{ids := Ids}}} when Fragment =/= <<>> ->
                    case lists:member(link_text(Source, Value, Fragment), Ids) of
                        true -> ok;
                        false -> error({missing_export_anchor, Source, Value})
                    end;
                _ -> ok
            end
    end.

decoded(Path) -> uri_string:percent_decode(Path).

%% uri_string documents an error tuple for a malformed escape such as `%zz`;
%% OTP 28 throws it instead.
link_text(Source, Value, Encoded) ->
    try uri_string:percent_decode(Encoded) of
        Text when is_binary(Text) -> Text;
        _ -> error({unsupported_export_link, Source, Value})
    catch throw:{error, _, _} -> error({unsupported_export_link, Source, Value})
    end.

%% Pages end in index.html; an asset with an HTML name is a page to its visitors too.
html(File) ->
    lists:member(string:lowercase(filename:extension(File)), [~".html", ~".htm"]).

%% The scanner sees markup, not where it came from; name the file here.
scanned(Source, Scan) ->
    try Scan()
    catch error:{Kind, Detail}:Stack when Kind =:= export_scan_limit;
            Kind =:= unsupported_export_element; Kind =:= unsupported_export_attribute;
            Kind =:= duplicate_html_id ->
        erlang:raise(error, {Kind, Source, Detail}, Stack)
    end.

regular(Path) ->
    {ok, #file_info{type = regular}} = file:read_link_info(Path),
    Path.

read(Path) ->
    {ok, Body} = file:read_file(regular(Path)),
    Body.

write(Directory, Relative, Body) ->
    Path = filename:join(Directory, binary_to_list(Relative)),
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, Body).
