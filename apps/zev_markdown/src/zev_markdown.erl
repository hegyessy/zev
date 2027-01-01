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
-define(MAX_SOURCE, 1024 * 1024).
-export([prepare/2, compile/2, templates/1, render/3, metadata/2]).

%% Developer-owned files only. No request data is parsed or cached.
-doc """
Recursively loads visible `.md` files into `#{documents => Documents}`.
Names are relative paths without extension. `zev_files:scan/1` excludes hidden
entries/descendant symlinks; missing directories yield empty snapshots.
Options/document format: `compile/2`.

Validates UTF-8; limits source to 1 MiB/file and 16 MiB total. Each worker
has a bounded heap and five-second timeout, and is stopped if the caller is
killed first. File failures preserve
exception class and wrap reasons as `{markdown_load_failed, Name, Path, Reason}`.
Reasons include `markdown_size_limit`, `invalid_markdown_utf8`, `markdown_parse_timeout`,
`{markdown_worker_failed, ExitReason}`, and `{error, CompileReason}` for worker
compilation exceptions, such as `{error, {invalid_markdown_url, Start}}`.
Discovery errors precede this wrapper.
""".
-spec prepare(file:filename_all(), map()) -> #{documents := map()}.
prepare(Directory, Options) ->
    validate_options(Options),
    Files = [{filename:rootname(Name, <<".md">>), Path} ||
        {Name, Path} <- zev_files:scan(Directory), filename:extension(Name) =:= <<".md">>],
    {Docs, _} = lists:foldl(fun({Name, Path}, {Acc, Total}) ->
        try
            Source = read_source(Path, min(?MAX_SOURCE, 16 * ?MAX_SOURCE - Total)),
            {Acc#{Name => compile_bounded(Source, Options, file)}, Total + byte_size(Source)}
        catch Class:Reason:Stack ->
            erlang:raise(Class, {markdown_load_failed, Name, Path, Reason}, Stack)
        end
    end, {#{}, 0}, Files),
    #{documents => Docs}.

%% Bound the read itself even if a file changed since discovery.
read_source(Path, Limit) ->
    {ok, File} = file:open(Path, [raw, read, binary]),
    try
        case file:read(File, Limit + 1) of
            eof -> <<>>;
            {ok, Data} when byte_size(Data) =< Limit -> Data;
            {ok, _} -> error(markdown_size_limit);
            {error, Reason} -> error(Reason)
        end
    after file:close(File) end.

validate_source(Source) when byte_size(Source) > ?MAX_SOURCE -> error(markdown_size_limit);
validate_source(Source) ->
    case unicode:characters_to_binary(Source, utf8, utf8) of
        Source -> ok;
        _ -> error(invalid_markdown_utf8)
    end.

-doc """
Returns the loaded binary document names, in unspecified order.
""".
-spec templates(#{documents := map()}) -> [binary()].
templates(#{documents := Docs}) -> maps:keys(Docs).

-doc """
Returns prepared HTML for `Name`, ignoring request data.
Raises `{unknown_template, Name}` when the document was not loaded.
""".
-spec render(binary(), map(), #{documents := map()}) -> iodata().
render(Name, _Ctx, Prepared) -> maps:get(html, document(Name, Prepared)).
-doc """
Returns prepared metadata; absent names raise `{unknown_template, Name}`.
The first top-level level-one heading supplies `title`; front matter overrides
it and supplies fields described by `compile/2`.
""".
-spec metadata(binary(), #{documents := map()}) -> map().
metadata(Name, Prepared) -> maps:get(metadata, document(Name, Prepared)).

document(Name, #{documents := Docs}) ->
    case maps:find(Name, Docs) of
        {ok, Doc} -> Doc;
        error -> error({unknown_template, Name})
    end.

compile_bounded(Source, Options, Mode) ->
    validate_source(Source),
    case bounded(fun() -> compile_document(Source, Options) end) of
        {ok, Doc} -> Doc;
        {error, {Class, Reason}} when Mode =:= file -> error({Class, Reason});
        {error, {Class, Reason}} -> erlang:raise(Class, Reason, []);
        {exit, Reason} -> error({markdown_worker_failed, Reason});
        timeout -> error(markdown_parse_timeout)
    end.

bounded(Fun) ->
    Parent = self(), Ref = make_ref(),
    %% The guard is linked, so it ends with a caller that is killed and stops
    %% the worker. It exits normally itself: a failed worker reaches the
    %% caller as this message, never as an exit signal.
    {Guard, Monitor} = spawn_opt(fun() -> Parent ! {Ref, guarded(Parent, Fun)} end, [link, monitor]),
    Outcome = receive
        {Ref, Result} -> erlang:demonitor(Monitor, [flush]), Result;
        {'DOWN', Monitor, process, Guard, Exit} -> {exit, Exit}
    end,
    %% A caller that traps exits finds no message from the guard.
    unlink(Guard),
    receive {'EXIT', Guard, _} -> ok after 0 -> ok end,
    Outcome.

guarded(Parent, Fun) ->
    process_flag(trap_exit, true),
    Guard = self(), Ref = make_ref(),
    Worker = spawn_opt(fun() ->
        Guard ! {Ref, try {ok, Fun()} catch Class:Reason -> {error, {Class, Reason}} end}
    end, [link, {max_heap_size, #{size => 8 * 1024 * 1024, kill => true, error_logger => false}}]),
    receive
        {Ref, Result} -> Result;
        {'EXIT', Worker, Reason} -> {exit, Reason};
        {'EXIT', Parent, Reason} -> exit(Worker, kill), exit(Reason)
    after 5000 ->
        exit(Worker, kill),
        receive {'EXIT', Worker, _} -> timeout end
    end.

%% Functional compilation is also usable without a running site or loader.
-doc """
Compiles developer-owned UTF-8 source into `#{html => Html, metadata => Metadata}`.
The 1 MiB input limit also applies to the body returned by a custom parser.
The parser and renderer run together in a separate heap-limited worker with
a five-second deadline. The worker is stopped if the caller is killed first;
its failures return as the errors below without sending the caller an exit
signal. Callbacks must not rely on the caller's process state.
Failures include `markdown_size_limit`, `invalid_markdown_utf8`,
`markdown_parse_timeout` and `{markdown_worker_failed, ExitReason}`.
These per-document limits do not make this a sandbox for visitor content.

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

In a link or image destination, a `%` that does not start an escape such as
`%20` is text: the link is kept and that `%` is written as `%25`, so the
destination `/sale?label=50%off` links to `/sale?label=50%25off`. Escapes must
decode to UTF-8: `/caf%C3%A9` is accepted and `/caf%E9` is rejected.

Option errors in `compile/2` and `prepare/2` raise
`{invalid_option, markdown, Key, Reason}`. Other errors include `{invalid_frontmatter_field, Field}` for invalid
promoted fields, `unsafe_markdown_url` for rejected schemes, and
`{invalid_markdown_url, Start}` for escapes that are not UTF-8, where `Start`
is at most the first 80 characters of the destination. Parser errors propagate.
""".
-spec compile(binary(), map()) -> #{html := iodata(), metadata := map()}.
compile(Source, Options) when is_binary(Source) ->
    validate_options(Options),
    compile_bounded(Source, Options, direct).

compile_document(Source, Options) ->
    {Frontmatter, Body} = case maps:get(frontmatter, Options, false) of
        false -> {#{}, Source};
        Parse ->
            {Fields, Parsed} = Parse(Source),
            true = is_binary(Parsed),
            validate_source(Parsed),
            {Fields, Parsed}
    end,
    true = is_map(Frontmatter), true = is_binary(Body),
    Doc = zev_markdown_document:compile(Body, Options),
    Doc#{metadata => maps:merge(maps:get(metadata, Doc), metadata_fields(Frontmatter))}.

validate_options(Options) when is_map(Options) ->
    case maps:keys(maps:without([trusted_html, frontmatter, linkify], Options)) of
        [] -> ok;
        Keys -> invalid(options, {unknown_keys, lists:sort(Keys)})
    end,
    lists:foreach(fun(Key) ->
        is_boolean(maps:get(Key, Options, false)) orelse invalid(Key, expected_boolean)
    end, [trusted_html, linkify]),
    case maps:get(frontmatter, Options, false) of
        false -> ok;
        Parse when is_function(Parse, 1) -> ok;
        _ -> invalid(frontmatter, expected_false_or_decoder)
    end;
validate_options(_) -> invalid(options, expected_map).

invalid(Key, Reason) -> error({invalid_option, markdown, Key, Reason}, []).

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
