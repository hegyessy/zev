%% A source transformation, independent of Markdown, HTTP, or a content store.
-module(zev_frontmatter).
-moduledoc """
Separates leading YAML front matter from source as `{Metadata, Body}`.

`parse/1` uses constrained YAML; `parse/2` accepts a custom decoder. Independent
of Markdown, HTTP, and stores. Keys remain binaries without creating atoms.
Recognition requires `---` as the complete first line after removing an optional
initial UTF-8 BOM.

Unsupported YAML: anchors (`&name`), aliases (`*name`), merge keys (`<<`), tab
indentation, and a second document. `parse/1` rejects each with the source line
instead of loading different data.
""".
-compile(warn_missing_doc).
%% Valid YAML of this size decodes within the worker's heap. Measured on
%% OTP 28 with yamerl 0.10.0, the densest valid lists first exceeded that heap
%% at 28,160 bytes, and mappings of short keys at about 42,000.
-define(MAX_BLOCK, 24576).
-export([parse/1, parse/2]).

-doc """
Parses with bundled YAML decoding. Supports binary-keyed mappings, nested
maps/lists in block or flow style, text, booleans, integers, floats, and `null`;
empty YAML yields `#{}`. Dates remain text. Rejects non-mapping roots,
non-text/duplicate keys, unsupported values, nesting beyond 16 levels, and
configured yamerl node extensions.

Unsupported, rejected with `{unsupported_frontmatter_yaml, Feature, SourceLine}`:

- `anchor`: `&name` before a value. Repeat the value where it is needed.
- `alias`: `*name` as a value, including unquoted text that starts with `*`.
- `merge_key`: an unquoted `<<` key. A quoted `"<<"` key is an ordinary key.
- `tab_indentation`: a tab in the whitespace that starts a line, before a key,
  list item, or value. Indent with spaces, comment lines included.
- `multiple_documents`: more YAML after a `...` line, or after a `---` line
  that is not the closing delimiter because something follows it on the line.
  The line is that marker's. Front matter is one document: close it with a
  line that is exactly `---`. A `...` line with nothing after it is accepted.

Quote text that starts with `&` or `*`. Those characters later in a value are
ordinary text, as are tabs and all of these shapes inside quoted text, block
text (`|`, `>`), and comments.

The block must be UTF-8. Control characters other than tab and line endings
are rejected in keys and in plain or quoted text.

Decoder exceptions raise `{frontmatter_decode_failed, {Class, Reason}}`.
Inner reasons include `frontmatter_expected_mapping`,
`frontmatter_expected_text_key`, `frontmatter_depth_limit`,
`{duplicate_frontmatter_key, Key, SourceLine}`,
`{unsupported_frontmatter_yaml, Feature, SourceLine}`,
`{invalid_frontmatter_utf8, SourceLine}` for the first byte that is not UTF-8,
`{invalid_frontmatter_character, SourceLine}` for a control character, and
`{invalid_yaml, SourceLine, Column, MessageBinary}`. Source lines count from the
start of the source: the opening delimiter is line 1. Delimiter/resource limits:
`parse/2`.
""".
-spec parse(binary()) -> {map(), binary()}.
parse(Source) -> parse(Source, fun zev_frontmatter_yaml:decode/1).

%% A developer-supplied decoder receives only the YAML block and returns a map
%% with binary keys. No parser-specific types escape this boundary.
-doc """
Parses leading front matter with `Decode`, which must return a binary-keyed map.
The decoder receives only block bytes, CRLF normalized to LF with LF appended to
each metadata line. It runs in a separate process with bounded heap and a two-second
timeout. That process is stopped if the caller is killed first, and its failures
return as the errors below without sending the caller an exit signal.
Returns bytes after the closing `---` unchanged; without an opening delimiter, returns
`{#{}, Source}` after removing an initial UTF-8 BOM.

Limits: the block may hold 24576 bytes (24 KiB) after normalization, and the
decoder may use a 16 MiB heap. Both report front matter that is too large.
The size limit is the one YAML front matter reaches: in measurements with the
bundled decoder, valid YAML of that size stayed within the heap. The heap limit
remains for custom decoders and for malformed input such as thousands of
unclosed brackets.
Keep long text and large data in the body or in separate files.

Errors: `frontmatter_missing_delimiter` for missing closure,
`frontmatter_size_limit` above 24576 normalized block bytes,
`frontmatter_memory_limit` when the decoder outgrows its heap,
`frontmatter_expected_mapping` for invalid output,
`{frontmatter_decode_failed, {Class, Reason}}` for decoder exceptions,
`{frontmatter_decode_failed, ExitReason}` for other worker exits, `frontmatter_timeout`.
""".
-spec parse(binary(), fun((binary()) -> map())) -> {map(), binary()}.
parse(<<239,187,191, Rest/binary>>, Decode) -> parse(Rest, Decode);
parse(Source, Decode) when is_binary(Source), is_function(Decode, 1) ->
    case line(Source) of
        {<<"---">>, Rest} ->
            {Yaml, Body} = block(Rest, [], 0),
            Metadata = bounded(fun() -> Decode(Yaml) end),
            case is_map(Metadata) andalso lists:all(fun is_binary/1, maps:keys(Metadata)) of
                true -> {Metadata, Body};
                false -> error(frontmatter_expected_mapping)
            end;
        _ -> {#{}, Source}
    end.

block(<<>>, _, _) -> error(frontmatter_missing_delimiter);
block(Source, Acc, Size) ->
    case line(Source) of
        {<<"---">>, Rest} -> {iolist_to_binary(lists:reverse(Acc)), Rest};
        {Line, Rest} ->
            Total = Size + byte_size(Line) + 1,
            case Total =< ?MAX_BLOCK of
                true -> block(Rest, [[Line, <<"\n">>] | Acc], Total);
                false -> error(frontmatter_size_limit)
            end
    end.

line(Source) ->
    case binary:split(Source, <<"\n">>) of
        [Line, Rest] -> {string:trim(Line, trailing, "\r"), Rest};
        [Line] -> {string:trim(Line, trailing, "\r"), <<>>}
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
    case Outcome of
        {ok, Value} -> Value;
        {error, Reason} -> error({frontmatter_decode_failed, Reason});
        %% The runtime kills a worker that outgrows its heap.
        {exit, killed} -> error(frontmatter_memory_limit);
        {exit, Reason} -> error({frontmatter_decode_failed, Reason});
        timeout -> error(frontmatter_timeout)
    end.

guarded(Parent, Fun) ->
    process_flag(trap_exit, true),
    Guard = self(), Ref = make_ref(),
    Worker = spawn_opt(fun() ->
        Guard ! {Ref, try {ok, Fun()} catch Class:Reason -> {error, {Class, Reason}} end}
    end, [link, {max_heap_size, #{size => 2 * 1024 * 1024, kill => true, error_logger => false}}]),
    receive
        {Ref, Result} -> Result;
        {'EXIT', Worker, Reason} -> {exit, Reason};
        {'EXIT', Parent, Reason} -> exit(Worker, kill), exit(Reason)
    after 2000 ->
        exit(Worker, kill),
        receive {'EXIT', Worker, _} -> timeout end
    end.
