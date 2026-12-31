# Optional Erlang HTML authoring

See the [application guide](../site/priv/views/docs/html.md) for a first
page and the [library reference](../site/priv/views/docs/libraries.md)
for the constructor API.

## Responsibility and dependencies

`zev_html` builds immutable trees and renders UTF-8 `iodata()`. It depends
only on `kernel` and `stdlib`. Applications add it explicitly. The `zev`
bundle, HTTP handlers, request state and layout selection are independent.

## Composition

Include `zev_html/include/zev_html.hrl` for element macros and diagnostics.
Each macro expands directly to a constructor call. Parent elements take a
child or list of children, with an optional attribute map first. Void elements
take only an optional map. Constructors also work without the header.

```erlang
summary(Book) ->
    Rows = fields(Book),
    ?Section([
        ?H2(~"Book details"),
        ?Dl([[?Dt(Label), ?Dd(Value)] || {Label, Value} <:- Rows]),
        [?P(~"Unsaved changes") || changed(Book)]
    ]).
```

A helper, branch or comprehension head returns a single value. Use a list for
siblings and `[]` for no output. The constructor flattens nested lists in
order. Use `?Fragment(Children)` when the result needs to be one tree.
Assignments, exceptions and scope follow Erlang rules throughout.

Use OTP 28 comprehensions directly in child lists. The transform checks
the head as a child and leaves generator patterns and filters to Erlang.

| Intent | Expression | Result |
| --- | --- | --- |
| Require each row to match | `[?Li(N) \|\| #{name := N} <:- Members]` | A missing name raises `badmatch`. Use `<-` to skip mismatches deliberately. |
| Show an optional child | `[?P(~"Empty") \|\| Members =:= []]` | A filter alone yields one child or none. |
| Pair two lists | `[[?Dt(K), ?Dd(V)] \|\| K <- Keys && V <- Values]` | Each pair emits two siblings. Unequal lengths raise `bad_generators`. |

In `maybe`, return siblings as a list from the last expression or the
selected `else` clause. A failed `?=` skips the rest of the body. Without
`else` the unmatched value becomes the result and must be a valid child.
A final `?=` without `else` always returns its right side, so diagnostics
can check that expression in the parent's context. Intermediate matches
can instead unpack data such as `{ok, Title}`.

## Compiler diagnostics

`zev_html_transform` inspects calls in modules that include the header.
It adds compiler errors and warnings alongside the original forms. It never
rewrites expressions or calls application code.

* A discarded constructor such as `?H1(Title), ?P(Body)` in a function body
  produces a warning. Return `[?H1(Title), ?P(Body)]` to keep both. An
  explicit `_ = Expr` discards the result intentionally.
* The check follows expression results through branches and lists. It
  does not infer what a helper returns or evaluate computed keys. Runtime
  validation still applies to every tree.

| Source position | Compile-time error | Correction |
| --- | --- | --- |
| Child | Nonempty character list, number, atom or function | Pass binary text or a list of children. Call a helper to get its result. |
| Attribute map | An element where the map belongs | Put siblings in one list. |
| Attribute key | Invalid name or two distinct keys with the same ASCII lowercase spelling | Use one valid name per attribute. |
| Attribute value | Boolean on a text attribute or another invalid literal | Use a binary, a boolean on a recognized boolean attribute, or `undefined` to omit it. |
| Text-only child | Element or raw markup inside `title`, `textarea`, `script` or `style` | Pass text. |

A later computed map key can replace a value. The earlier key still exists,
so its spelling and collisions remain checkable. Keep the original expressions
and inspectable trees. The [rendering measurement](#rendering-cost)
does not justify replacing static elements with raw markup.

## Tree and serializer

The public constructors are `element/2,3`, `void/1,2`, `text/1`, `raw/1`,
`fragment/1`, and `document/1`. `normalize/1` returns a checked tree;
`render/1` normalizes and serializes the complete input. Exported types describe
trees, children, names, attribute maps and values, ordered attributes, and paths.

```erlang
{text, UTF8Binary}
{element, LowercaseTagBinary, OrderedAttributes, ChildNodes}
{fragment, ChildNodes}
{document, HtmlNode}
{raw, TrustedUTF8Binary}
```

This is an in-process API, not a persistence or network protocol. A document
requires exactly one explicit `html` element after fragment flattening and emits
`<!doctype html>`; nested documents are invalid. No document wrapping is inferred.
Standard void classification comes from the inventory, never a caller flag.

Implicit text uses UTF-8 binaries. Proper nested lists flatten; `[]` contributes
nothing. Bare character lists fail with `implicit_charlist`; explicit `text/1`
accepts Unicode character data. Arbitrary numbers, maps, atoms, funs, or tuples
are not implicitly formatted or dropped. `raw/1` accepts byte iodata with valid
UTF-8 and preserves it verbatim without sanitization.

`classes/1` joins a flat list of binary groups and `{Binary, Boolean}` entries,
keeping included nonempty groups in order. Excluded groups are skipped before
value validation; it does not tokenize, deduplicate, or escape. `attrs/1` converts pairs and
conditional `{Name, Value, Boolean}` triples to an ordinary attribute map.
Excluded triples contribute no entry; selected names/values use the existing
checks, including duplicate detection. ARIA booleans become binary text; HTML
boolean omission remains unchanged. Neither helper extends the transform or
validates ARIA roles/state vocabulary.

Attribute constructors accept maps with developer-owned atom or binary names.
Names fold to ASCII lowercase; conservative ASCII syntax and collisions are
checked without creating atoms. Map attributes sort by binary name; hand-built
pair lists retain order and reject duplicates. Values are UTF-8 binaries,
`undefined` for omission, or booleans for recognized boolean attributes. Empty
binary remains present. ARIA/data booleans require text. Normalization merges
adjacent text across fragments before changing CR/CRLF to LF, replaces NUL with
U+FFFD in text/attributes, and removes empty text. Root fragments remain fragments;
normalization is idempotent. Raw bytes remain unchanged.

Normal text escapes ampersands and angle brackets; quoted attributes also
escape double quotes. Text-only parents reject element and raw children.
`title`/`textarea` escape text; script/style and generic raw-text elements check
complete text payloads for parser-dangerous sequences before emitting unescaped
text. ASCII-insensitive closing openings followed by HTML whitespace, slash,
`>`, or payload end are rejected. Scripts additionally reject `<!--` and matching
`<script` openings. Checks span adjacent text segments. Leading LF in supported
`pre`/`textarea`/`listing` contexts is preserved against the parser's initial
newline removal. External scripts and styles avoid inline payload restrictions.

Invalid inputs raise `error({invalid_html, Reason, Path})`; the library reference
owns the current vocabulary. Paths contain `tag`, `document`, `{child, Index}`,
`{attribute, Name}`, and `{class, Index}` for class-helper entries. Diagnostics report hazards without copying entire
potentially sensitive payloads. Constructors check the values they convert
and share existing child nodes. A hand-built child can retain an atom tag
or contain an invalid value until `normalize/1` or `render/1` checks it.
Use `normalize/1` before inspecting canonical names. Paths are built in
reverse order and reversed only to report an error.

## Rendering cost

Building a chain of elements checks each new name once. Rendering ordinary
elements checks names, sorted attributes and UTF-8 while emitting iodata.
Text that needs no escaping can reuse the original binary. Text-only and
leading-newline elements use full normalization on their own subtree.

If the renderer encounters a noncanonical shape, a carriage return in
ordinary text or attributes, or a validation failure, it starts again at
the root with `serialize(normalize(Tree))`. This keeps CR/LF pairs intact
across fragments and lets the same checks decide which error to report first.

On macOS arm64 with OTP 28.5.0.11, building and rendering the 100-row
members page took **0.47 ms** per page. This is the local median of seven batches of 300 pages, excluding
row generation, flattening and HTTP.

From the repository root on OTP 28, compare your working copy with
`main`. It also compares rendered bytes or complete errors for 300,000
hand-built inputs and 300,000 inputs built through constructors.

```sh
OUT="$(mktemp -d)"
git show origin/main:apps/zev_html/src/zev_html.erl > "$OUT/zev_html.erl"
escript scripts/fixtures/render_measurement/compare "$OUT/zev_html.erl"
```

## Generated surface

`apps/zev_html/priv/elements.term` owns macro names, element names, void status,
text modes, leading-newline behavior, and boolean attribute metadata.
`scripts/generate_html` writes the committed header and `zev_html_tags` inventory;
`--check` compares generated bytes without rewriting files.

The reviewed macros cover document structure; headings and common sections;
links and emphasis; ordered, unordered and definition lists; forms; tables with
explicit sections; images; details/summary; pre/code; and standard void elements.
`?Fragment`/`?Document` are explicit grouping/root constructors. Generic names
support custom HTML elements and raw-text `iframe`, `noembed`, `noframes`, and
`xmp`; generic `listing` preserves leading-newline behavior. `plaintext`,
scripting-dependent `noscript`, and namespace roots `svg`/`math` are unsupported
structured elements. Rejecting namespace roots prevents HTML raw-text rules from
being applied inside foreign content. The inventory does not promise complete
WHATWG coverage, content-model checking, or SVG/MathML namespaces.

## Existing views and application verification

Pages return `zev_html:render(Tree)` through the existing `zev_page` callback.
`zev_view:view/2` carries presentation overrides; existing response options carry
status and headers. An application-owned renderer can use the same constructor
API in `render/3`, with normal explicit registration. Request input never selects
module atoms automatically.

A DSL layout unwraps existing tagged content explicitly with
`zev_html:raw(zev_view:content(Content))`; scoped Mustache/Markdown fragments use
the same conversion. Existing `{zev_html, Iodata}` rendered content is not a tree
node. Mixed engines preserve escaping, fragment input scoping, diagnostics, and
the single-layout boundary. A complete tree ends before rendered layout content
is inserted; there is no universal cross-engine tree.

Canonical `html_*.txt` snippets under `docs/site/priv/docs/snippets/` assemble a
disposable `html_notes` app. They are displayed by the Views/Libraries guides and
executed by the HTML integration check. The repository keeps only its small Hello
verification app. `scripts/test_html` checks generated installation, independent
constructors, layouts, raw interop, browsers, source changes and compiler-error
recovery, literal Tailwind discovery, and a relocated release. Package consumers
and closure checks also belong to distribution integration. Compiler and browser
tools are development dependencies, not request-time services. Successful Erlang
source reload recompiles and restarts the app; it is not state-preserving resource
reload.

From the framework root on OTP 28, run `escript scripts/test_html_syntax`.
It builds standalone consumers with and without the header, verifies their
HTML and checks that enabling diagnostics preserves the original forms and
produces identical deterministic BEAM code for the macro example.
Pass `--output DIR` to inspect the expanded `maybe` and its constructor
calls in `DIR/html_syntax_consumer.E`.
Run `escript scripts/generate_html --check` to verify the committed header
and tag metadata, `rebar3 eunit --application zev_html` for the library and
compiler tests, and `escript scripts/test_html` for the generated app.
Distribution integration includes that app and each independent package's tests.

## Deliberate limits

Escaping does not sanitize URLs, JavaScript, CSS, or raw HTML. Generic attributes
are application-controlled. Browser repair can change invalid authored nesting,
so serializer success is not a complete DOM-equivalence guarantee. There is no
live state, event transport, hydration, DOM diffing, key identity, wire format,
automatic discovery, default-engine switch, routing change or namespace model
in this feature.
