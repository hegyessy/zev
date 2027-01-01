Use `zev_html` when you want to build a page with Erlang functions. Here a team page turns each gardener’s name and role into a list item. The library checks the [HTML tree](/docs/glossary#html-tree) and escapes the text when you render it.

## Add it {#add}

Start in `fieldnotes/` from [Your first app](/docs/getting-started) with the server stopped. Run `bin/zev add html --dry-run` to preview setup, then `bin/zev add html` and `bin/zev build`. Setup adds the dependency and its application entry.

For manual setup, add the following entry to `deps` in `rebar.config` at the same version as the rest of Ze'ev. Add `zev_html` to `applications` in your `.app.src` file.

@snippet html_install "rebar.config · additional dependency entry"

## Use it {#use}

Add `{get, ~"/team", zev_view:page(fieldnotes_team_page)}` to the route list in `src/fieldnotes.erl`. Create the page module below. The header supplies element macros like `?H1` and `?Ul`. The page returns finished HTML from `render/1` and the layout wraps it as usual.

@snippet html_team_page "src/fieldnotes_team_page.erl"

Run `bin/zev server --port 4000` and open [the team page](http://127.0.0.1:4000/team). Expect “Meet the gardeners” followed by Ada and Sam with their roles.

`Rows` is a list comprehension. It builds one `?Li` per member, in order. The `<:-` in OTP 28 requires every member to match the pattern. A missing name or role raises an error.

Pass a single child directly, as in `?H1(Title)`. To add attributes, put a map first, as in `?Ul(#{class => ~"team"}, Rows)`. Elements such as `?Input` take only an optional attribute map.

For siblings, return a list like `[?H1(Title), ?Ul(Rows)]`. Nested lists keep their order. This works inside a helper or a `case` branch too. Without the brackets, `?H1(Title), ?Ul(Rows)` in a function body discards the heading because Erlang returns only the last expression.

`zev_html:render/1` escapes ordinary text and attributes. A name containing `<b>` appears literally. Use `zev_html:raw/1` only for trusted, already rendered HTML. Unwrap a layout’s `content` slot first with `zev_view:content/1`. The [member editor](/docs/live-member-editor#application) shows a complete document.

### Conditions and loops {#conditions-and-loops}

Give each gardener a watering day. Add this helper to the team page, then put a comma and `shifts([~"Monday", ~"Tuesday"], Members)` after `?Ul(Rows)` in the list of children. Expect Monday paired with Ada and Tuesday with Sam.

@snippet html_shifts "src/fieldnotes_team_page.erl · shifts/2"

- **Require a field.** The strict generator `<:-` raises `badmatch` if a member lacks a name. A pattern with `<-` skips nonmatching items. Use that when you mean to leave them out.
- **Show something once.** With only a filter after `||`, the comprehension returns one paragraph when the condition is true and `[]` otherwise. Try `shifts([], [])` to see “No shifts yet.”
- **Pair two lists.** The zip operator `&&` takes one day and one name at a time. Unequal lengths raise `bad_generators`. A comma between generators would pair every day with every name.
- **Return siblings.** Each pair produces a list containing a term and its description. The definition list flattens those lists in order.

### Return siblings from a maybe expression {#maybe}

Suppose a lookup returns `{ok, Name}` or `not_found`. Add this helper to the team page. To try it, replace `?Ul(Rows)` with `[member({ok, ~"Ada"}), ?Ul(Rows)]` in `render/1`.

@snippet html_maybe "src/fieldnotes_team_page.erl · member/1"

The `?=` match binds `Name` to `~"Ada"`. The last expression returns a heading and paragraph in a list. Try `member(not_found)` to see the two children from `else`. A comma between two elements outside a list discards the first one and produces a compiler warning.

If you omit `else`, a failed match returns the unmatched value. A result like `{error, missing}` cannot be a child and raises `invalid_child`. Handle that case explicitly or return `[]` to show nothing.

### Return a page or a fragment {#handler}

For a short page, return a finished response directly from a route handler. In `src/fieldnotes.erl`, add `-include_lib("zev_html/include/zev_html.hrl").` below the module declaration, add `zev:get(~"/welcome/:name", fun welcome/1)` to the route list and define `welcome/1`.

@snippet html_welcome "src/fieldnotes.erl · welcome/1"

Open `/welcome/Ada` to see a greeting in your layout. `zev:html(Ctx, Tree)` returns HTTP 200. A name longer than 30 characters gets an explanation with HTTP 422 in the same layout.

When only the names vary, a [Mustache partial](/docs/components#use) can repeat the same markup. To reuse a piece you already build in Erlang, pass it to a template as a fragment. Keep the same route and replace `welcome/1` with this version.

@snippet html_welcome_fragment "src/fieldnotes.erl · alternative welcome/1"

Create `priv/views/welcome.mustache` containing `<h1>Welcome, {{data.badge}}!</h1>`. At `/welcome/Ada`, inspect the heading to find `<strong>Ada</strong>`. At `/welcome/A%26B` you see **A&B**. The fragment escapes the name and inserts the rendered element without adding a second layout.

Use `zev:fragment(Tree)` for a Zev HTML tree and `zev_view:fragment(Ctx, Name)` for a named template. Insert fragments where HTML elements belong. Keep ordinary values in attributes. A complete `zev_html:document/1` can be the whole response when the layout is disabled. Putting it in a fragment or another layout raises a `nested_document` error.

A `zev_html:tree()` still needs rendering. The `{zev_html, Iodata}` value that a layout receives from `zev_view` already contains rendered HTML. Use `zev:fragment/1` to convert a tree and `zev_view:content/1` to read the resulting slot.

### Escaping by context

| Where the value goes | Characters escaped |
| --- | --- |
| Ordinary Zev HTML text | Ampersand, less-than and greater-than |
| Zev HTML attributes | The same three plus double quotes |
| `zev_view:escape/1` and rewritten static links | All five, including single and double quotes |

Zev HTML also replaces a NUL character with U+FFFD in ordinary text and attribute values. The view and link helpers leave other bytes alone. Pass original values to each helper so entity references are escaped only once.

## Limits {#limits}

Use UTF-8 binaries such as `~"Hello"` for text. Convert character lists with `zev_html:text/1` and integers with `integer_to_binary/1`.

The header enables a [parse transform](/docs/glossary#parse-transform) that checks the source when you compile. It warns about discarded elements and points to literal mistakes by file, line and column.

- For `?P("Hello")`, use `?P(~"Hello")`. Convert numbers and atoms to binary text explicitly. Move calculations out of a `fun() -> ... end` child and pass the children as a list.
- Write each attribute once. The names `class` and `~"CLASS"` collide. Use valid names and binary values such as `maxlength => ~"12"`. Only boolean attributes such as `disabled` accept `true` or `false`.
- Pass text to `?Title`, `?Textarea`, `?Script` and `?Style`. For example, replace `?Title(?Strong(~"News"))` with `?Title(~"News")`. Raw markup also fails here.

Constructors check computed values at runtime. They reject a stored function without calling it. Rendering checks the complete tree. The error `{invalid_html, Reason, Path}` identifies the problem and its location.

Two changes in 0.10.0 can affect existing views.

- The compiler rejects invalid signed literals such as `?P(-1)`. Use `?P(~"-1")` for text. It also checks literal binary attribute names, detects duplicate names even across a computed key, and checks the value of a final `?=` in a `maybe` without `else`.
- If you build tuples by hand, a parent can keep a child such as `{element, p, [], []}` unchanged. Call `zev_html:normalize/1` before inspecting the tree to validate every child and convert names to lowercase binaries. Otherwise, errors inside a child can surface at `render/1` with a path from the root.

Some HTML nesting rules go unchecked. SVG and MathML are unsupported. Validate URLs separately and keep untrusted data out of scripts and raw HTML.

## Go further {#next}

- [Fieldnotes: a live greeting](/docs/fieldnotes-live) uses these macros to render an interactive region.
- [Libraries](/docs/libraries#html) has the Erlang shell examples for the constructors, classes and attributes, and how to use `zev_html` without the rest of Ze'ev.
- [Live components](/docs/live-components) use the same macros for regions that update in place.
- In an Erlang shell, `h(zev_html).` lists the constructors and every error reason.
