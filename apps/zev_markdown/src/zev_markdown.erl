-module(zev_markdown).
-moduledoc """
Static Markdown rendering for developer-owned files, excluding visitor-written Markdown.

`prepare/2` loads an immutable view snapshot; `compile/2` converts one binary
independently. Rendering returns prepared HTML without interpreting request data
or Mustache tags. Loading does not publish routes.

Raw HTML is escaped unless `trusted_html` permits it without sanitization.
Links/images accept relative URLs, anchors, HTTP, HTTPS, and mailto; other schemes
are rejected.
""".
-compile(warn_missing_doc).
-behaviour(zev_renderer).
-include_lib("kernel/include/file.hrl").
-export([prepare/2, compile/2, templates/1, render/3, metadata/2]).

%% Developer-owned files only. No request data is parsed or cached.
-doc """
Recursively loads visible `.md` files into `#{documents => Documents}`.
Names are relative paths without extension. `zev_files:scan/1` excludes hidden
entries/descendant symlinks; missing directories yield empty snapshots.
Options/document format: `compile/2`.

Validates UTF-8; limits source to 1 MiB/file and 16 MiB total. Each monitored
worker has a bounded heap and five-second timeout. File failures preserve
exception class and wrap reasons as `{markdown_load_failed, Name, Path, Reason}`.
Reasons include `markdown_size_limit`, `markdown_parse_timeout`,
`{markdown_worker_failed, ExitReason}`, and `{error, CompileReason}` for worker
compilation exceptions. Discovery errors precede this wrapper.
""".
prepare(Directory, Options) ->
    validate_options(Options),
    Files = [{filename:rootname(Name, <<".md">>), Path} ||
        {Name, Path} <- zev_files:scan(Directory), filename:extension(Name) =:= <<".md">>],
    {Docs, _} = lists:foldl(fun({Name, Path}, {Acc, Total}) ->
        try
            {ok, #file_info{size = Size}} = file:read_file_info(Path),
            case Size =< 1024 * 1024 andalso Total + Size =< 16 * 1024 * 1024 of
                true -> ok;
                false -> error(markdown_size_limit)
            end,
            {ok, Source} = file:read_file(Path),
            %% Recheck after reading, including a file changed during discovery.
            true = byte_size(Source) =< 1024 * 1024,
            true = Total + byte_size(Source) =< 16 * 1024 * 1024,
            Source = unicode:characters_to_binary(Source, utf8, utf8),
            {Acc#{Name => compile_bounded(Source, Options)}, Total + byte_size(Source)}
        catch Class:Reason:Stack ->
            erlang:raise(Class, {markdown_load_failed, Name, Path, Reason}, Stack)
        end
    end, {#{}, 0}, Files),
    #{documents => Docs}.

-doc """
Returns the loaded binary document names, in unspecified order.
""".
templates(#{documents := Docs}) -> maps:keys(Docs).

-doc """
Returns prepared HTML for `Name`, ignoring request data.
Raises `{unknown_template, Name}` when the document was not loaded.
""".
render(Name, _Ctx, Prepared) -> maps:get(html, document(Name, Prepared)).
-doc """
Returns prepared metadata; absent names raise `{unknown_template, Name}`.
The first top-level level-one heading supplies `title`; front matter overrides
it and supplies fields described by `compile/2`.
""".
metadata(Name, Prepared) -> maps:get(metadata, document(Name, Prepared)).

document(Name, #{documents := Docs}) ->
    case maps:find(Name, Docs) of
        {ok, Doc} -> Doc;
        error -> error({unknown_template, Name})
    end.

compile_bounded(Source, Options) ->
    Parent = self(), Ref = make_ref(),
    {Pid, Monitor} = spawn_opt(fun() ->
        Result = try {ok, compile(Source, Options)}
            catch Class:Reason -> {error, {Class, Reason}} end,
        Parent ! {Ref, Result}
    end, [monitor, {max_heap_size, #{size => 8 * 1024 * 1024, kill => true, error_logger => false}}]),
    receive
        {Ref, {ok, Doc}} -> erlang:demonitor(Monitor, [flush]), Doc;
        {Ref, {error, Reason}} -> erlang:demonitor(Monitor, [flush]), error(Reason);
        {'DOWN', Monitor, process, Pid, Reason} -> error({markdown_worker_failed, Reason})
    after 5000 ->
        exit(Pid, kill),
        receive {'DOWN', Monitor, process, Pid, _} -> ok end,
        receive {Ref, _} -> ok after 0 -> ok end,
        error(markdown_parse_timeout)
    end.

%% Functional compilation is also usable without a running site or loader.
-doc """
Compiles into `#{html => Html, metadata => Metadata}` without `prepare/2`'s
worker timeout or source-size limits.

Accepted options:

- `trusted_html`: boolean, default `false`.
- `linkify`: boolean, default `false`. With `true`, link bare `http://` and
  `https://` addresses in prose. Use a lowercase scheme and a dotted ASCII
  domain whose last part has two or more letters. Ports are optional and
  numeric. Paths can contain Unicode. Start an address at the beginning of
  text, after whitespace or after an opening parenthesis.
  Sentence punctuation and unmatched closing parentheses stay outside links.
  Bare email and `www.` addresses stay plain. Use a code span for literal
  examples or write `https&#58;//garden.example` for plain text. Markdown
  can remove backslashes before punctuation before link detection. With `trusted_html`
  enabled, documents containing raw HTML skip bare links to avoid nesting
  anchors inside authored HTML.
- `frontmatter`: `false` (default) or a one-argument parser returning
  `{Fields, Body}` from `Source`; fields must be a binary-keyed map and body a
  binary. `fun zev_frontmatter:parse/1` implements this contract.

Nonempty fields are retained under metadata `frontmatter`. Text `title`,
`description`, `slug`, `date`, `layout`, boolean `draft`, and `tags`/`styles`
(lists of binaries) are promoted to atom metadata keys. Front matter overrides
the first level-one heading's title. This adapter checks field types only;
`zev_content` validates publication dates, resolves allowlisted layouts, and
turns adjacent stylesheet filenames into URLs for path-bound collections.
Outside a path-bound collection, promoted `styles` become `zev_view` stylesheet
defaults without rewriting. Supply root-relative or HTTP(S) URLs there;
relative filenames are rejected by view URL validation. A metadata `layout`
does not select a layout outside a bound collection.

Tables are enabled; footnotes disabled. Headings receive generated IDs, with
numeric suffixes for repeats. Explicit `{#id}` suffixes require an ASCII letter
followed by letters, digits, underscores, or hyphens; already-used explicit IDs
raise `{duplicate_heading_id, Id}`.

Errors: `{unknown_markdown_options, Keys}`, `invalid_trusted_html`, `invalid_linkify`,
`invalid_frontmatter_parser`, `{invalid_frontmatter_field, Field}` for invalid
promoted fields, `unsafe_markdown_url` for rejected schemes. Malformed URL
decoding can fail; parser errors propagate.
""".
compile(Source, Options) when is_binary(Source), is_map(Options) ->
    validate_options(Options),
    {Frontmatter, Body} = case maps:get(frontmatter, Options, false) of
        false -> {#{}, Source};
        Parse -> Parse(Source)
    end,
    true = is_map(Frontmatter), true = is_binary(Body),
    Doc = zev_markdown_document:compile(Body, Options),
    Doc#{metadata => maps:merge(maps:get(metadata, Doc), metadata_fields(Frontmatter))}.

validate_options(Options) ->
    case maps:keys(maps:without([trusted_html, frontmatter, linkify], Options)) of
        [] -> ok;
        Keys -> error({unknown_markdown_options, Keys})
    end,
    case is_boolean(maps:get(trusted_html, Options, false)) of
        true -> ok; false -> error(invalid_trusted_html)
    end,
    case is_boolean(maps:get(linkify, Options, false)) of
        true -> ok; false -> error(invalid_linkify)
    end,
    case maps:get(frontmatter, Options, false) of
        false -> ok;
        Parse when is_function(Parse, 1) -> ok;
        _ -> error(invalid_frontmatter_parser)
    end.

metadata_fields(Fields) when map_size(Fields) =:= 0 -> #{};
metadata_fields(Fields) ->
    true = lists:all(fun is_binary/1, maps:keys(Fields)),
    lists:foldl(fun({Key, Kind}, Acc) ->
        case maps:find(atom_to_binary(Key), Fields) of
            error -> Acc;
            {ok, Value} ->
                Valid = case Kind of
                    text -> is_binary(Value);
                    boolean -> is_boolean(Value);
                    texts -> is_list(Value) andalso lists:all(fun is_binary/1, Value)
                end,
                case Valid of
                    true -> Acc#{Key => Value};
                    false -> error({invalid_frontmatter_field, Key})
                end
        end
    end, #{frontmatter => Fields}, [{title, text}, {description, text}, {slug, text},
        {draft, boolean}, {date, text}, {tags, texts}, {layout, text}, {styles, texts}]).
