## All libraries {#packages}

The `zev` bundle depends on `zev_files`, `zev_http`, `zev_web`, `zev_view`, and `zev_mustache`; install others as needed. Each library is an Erlang [application](/docs/glossary#application).

Terms: [middleware](/docs/glossary#middleware), [adapter](/docs/glossary#adapter), [resource](/docs/glossary#resource), [session](/docs/glossary#session), [Mnesia](/docs/glossary#mnesia), [CSRF](/docs/glossary#csrf), and [CORS](/docs/glossary#cors). Front matter is a metadata block at the start of a file; YAML is a text format for named values.

<div class="table-wrap"><table class="library-index"><thead><tr><th>Library</th><th>What it does</th><th>Explained in</th></tr></thead><tbody>
<tr><td><code>zev</code></td><td>Defaults and <a href="/docs/glossary#supervisor">supervised startup</a>; assembles the common libraries. <code>zev_test</code> supports socket-free form journeys.</td><td><a href="/docs/how-it-works">Guide</a></td></tr>
<tr><td><code>zev_cli</code></td><td>Project scaffolding and rebar3 command shortcuts.</td><td><a href="/docs/cli">Guide</a></td></tr>
<tr><td><code>zev_router</code></td><td>Independent HTTP method/path matching.</td><td><a href="/docs/routing">Guide</a></td></tr>
<tr><td><code>zev_http</code></td><td>Request/response helpers and functional middleware; <code>zev_form</code> casts declared form fields and prepares redisplay.</td><td><a href="/docs/routing">Guide</a></td></tr>
<tr><td><code>zev_web</code></td><td>Web composition, ordinary form feedback with <code>zev_enhance</code>, and the Cowboy adapter.</td><td><a href="/docs/how-it-works">Guide</a> · <a href="/docs/live-components#shared">Shared updates</a></td></tr>
<tr><td><code>zev_channels</code></td><td>OTP-only memberships, requests and current views. Includes <code>zev_events</code>, <code>zev_batch</code> and <code>zev_presence</code>. Source preview.</td><td><a href="/docs/channels#server">Channels</a></td></tr>
<tr><td><code>zev_relay</code></td><td>Combine topic changes into one outstanding notification per peer. Source preview.</td><td><a href="/docs/channels#peers">Server notifications</a></td></tr>
<tr><td><code>zev_tracker</code></td><td>Monitor local connections and expire remote membership with <code>zev_replica</code>. Source preview.</td><td><a href="/docs/channels#peers">Shared presence</a></td></tr>
<tr><td><code>zev_websocket</code></td><td>Optional Cowboy adapter for JSON clients. Source preview.</td><td><a href="/docs/channels">WebSocket protocol</a></td></tr>
<tr><td><code>zev_view</code></td><td><a href="/docs/glossary#page-module">Page callbacks</a>, <a href="/docs/glossary#engine">renderer</a> adapters, and <a href="/docs/glossary#layout">layouts</a>.</td><td><a href="/docs/views">Guide</a></td></tr>
<tr><td><code>zev_live</code></td><td>Live components with independent processes, draft recovery and one browser stream.</td><td><a href="/docs/live-components">Guide</a></td></tr>
<tr><td><code>zev_html</code></td><td>Build HTML trees from Erlang values, check them and render escaped HTML.</td><td><a href="/docs/html">Guide</a></td></tr>
<tr><td><code>zev_mustache</code></td><td>Mustache renderer adapter for zev_view.</td><td><a href="/docs/templates">Guide</a></td></tr>
<tr><td><code>zev_markdown</code></td><td>Static Markdown <a href="/docs/glossary#template">templates</a> and metadata.</td><td><a href="/docs/markdown">Guide</a></td></tr>
<tr><td><code>zev_firestore</code></td><td>Read and edit one Firestore document with revision checks. Source preview.</td><td><a href="/docs/adapters#firestore">Guide</a></td></tr>
<tr><td><code>zev_frontmatter</code></td><td>YAML front matter, independent of rendering and routing.</td><td><a href="/docs/markdown">Guide</a></td></tr>
<tr><td><code>zev_content</code></td><td>Prepared content collections with article lookup and listings.</td><td><a href="/docs/content-collections">Guide</a></td></tr>
<tr><td><code>zev_static</code></td><td>HTML/asset export from explicit paths and a rendering function.</td><td><a href="/docs/static-export">Guide</a></td></tr>
<tr><td><code>zev_asset_manifest</code></td><td>Optional strict build-manifest validation, file verification, and URL lookup; OTP only.</td><td><a href="/docs/asset-manifests">Guide</a></td></tr>
<tr><td><code>zev_files</code></td><td>Startup file discovery for adapters.</td><td><a href="/docs/static-assets">Guide</a></td></tr>
<tr><td><code>zev_store</code></td><td>Models, queries, transactions and connection supervision.</td><td><a href="/docs/state">Guide</a></td></tr>
<tr><td><code>zev_libsql</code></td><td>Store model records on a libSQL server. Source preview.</td><td><a href="/docs/adapters#libsql">Guide</a></td></tr>
<tr><td><code>zev_sqlite</code></td><td>Native tables in a SQLite file. Build with a C compiler.</td><td><a href="/docs/adapters#sqlite">Guide</a></td></tr>
<tr><td><code>zev_postgres</code></td><td>PostgreSQL adapter for a shared database.</td><td><a href="/docs/postgresql">Guide</a></td></tr>
<tr><td><code>zev_surrealdb</code></td><td>Read and edit individual JSON documents in SurrealDB 4. Source preview.</td><td><a href="/docs/adapters#surrealdb">Document edits</a></td></tr>
<tr><td><code>zev_supabase</code></td><td>Supabase Auth and Data API access; independently usable with OTP only.</td><td><a href="/docs/supabase">Guide</a></td></tr>
<tr><td><code>zev_supabase_web</code></td><td>Optional sign-in, registration/recovery, durable session setup, protected routes and scoped Supabase access for browser sessions and bearer APIs.</td><td><a href="/docs/supabase">Guide</a></td></tr>
<tr><td><code>zev_session</code></td><td>Server-side sessions; each session change completes as one operation.</td><td><a href="/docs/sessions">Guide</a></td></tr>
<tr><td><code>zev_session_mnesia</code></td><td>Mnesia session store that survives restarts, for a single server.</td><td><a href="/docs/durable-sessions">Guide</a></td></tr>
<tr><td><code>zev_session_redis</code></td><td>Share browser sessions on a Redis or Valkey primary. Source preview.</td><td><a href="/docs/sessions#redis">Guide</a></td></tr>
<tr><td><code>zev_csrf</code></td><td>Session-bound CSRF protection for forms and browser APIs.</td><td><a href="/docs/sessions#add">Guide</a></td></tr>
<tr><td><code>zev_passkey</code></td><td>Experimental passkey sign-in for apps with sessions: one-time challenge, the <code>&lt;pass-key&gt;</code> browser element, and answer checks.</td><td><a href="/docs/auth#passkeys">Guide</a></td></tr>
<tr><td><code>zev_webauthn</code></td><td>Experimental passkey (WebAuthn) checks and a simulated device for tests; independently usable with OTP only.</td><td><a href="/docs/auth#passkeys">Guide</a></td></tr>
<tr><td><code>zev_cors</code></td><td>Explicit browser cross-origin response permissions.</td><td><a href="/docs/sessions#cross-origin">Guide</a></td></tr>
<tr><td><code>zev_env</code></td><td>Explicit, validated environment configuration.</td><td><a href="/docs/configuration#environment">Guide</a></td></tr>
<tr><td><code>zev_dev</code></td><td>Opt-in development file watcher.</td><td><a href="/docs/development">Guide</a></td></tr>
<tr><td><code>zev_tailwind</code></td><td>Standalone Tailwind CSS build integration.</td><td><a href="/docs/tailwind">Guide</a></td></tr>
</tbody></table></div>

## Install a library {#install}

Requires Erlang/OTP 28+ and [rebar3](/docs/glossary#rebar3). For a complete new app, use [Your first app](/docs/getting-started).

In a generated app, preview the setup you need. For example, run `bin/zev add html --dry-run` from the app folder. If the plan looks right, run `bin/zev add html` and then `bin/zev build`.

See the setup commands for [sessions, data or HTML](/docs/cli#add-libraries), [Live components](/docs/cli#add-live), [content](/docs/cli#add-content), [static export](/docs/cli#add-export) and [Tailwind](/docs/cli#add-tailwind). For a standalone Erlang project, install just the libraries you use.

<ol>
<li>Add the dependency below to your project's <code>rebar.config</code>, preserving existing entries. The requirement accepts compatible fixes to that release. If the project was not made with <code>zev new</code>, also copy the <code>{hex, ...}</code> entry from an app that was. It holds the package registry's address and public key.</li>
</ol>

@snippet dependency "rebar.config · router-only example"

<ol start="2">
<li>Add <code>zev_router</code> to <code>applications</code> in <code>src/your_app.app.src</code>. This list declares runtime dependencies; <code>rebar.config</code> declares where to fetch them.</li>
</ol>

<pre tabindex="0"><code>{applications, [kernel, stdlib, zev_router]},</code></pre>

<ol start="3">
<li>From your project folder, run <code>rebar3 compile</code>. It downloads and builds the router; successful completion makes it available to your code.</li>
<li>Commit <code>rebar.config</code>, your <code>.app.src</code>, and generated <code>rebar.lock</code> with your project. The lockfile records exact versions. Ignore <code>_build/</code>, which holds dependencies and compiled files.</li>
</ol>

For another library, change the dependency name and runtime application entry. Use the same version for all Ze'ev libraries.

## A router on its own {#router}

From your router-only project folder, run `rebar3 shell`, then paste:

@snippet router "Erlang shell"

The result contains the target [atom](/docs/glossary#atom) `greeting` and decoded parameters. Methods and paths use [binaries](/docs/glossary#binary). Other results: `not_found`, `{method_not_allowed, Methods}`, or `{error, bad_path}`. The router opens no listener and generates no HTTP responses.

With the router loaded, continue in the same shell to list explicit declarations:

@snippet router_inventory "Erlang shell · inventory"

Declarations retain parameters and targets, sorted by path then method. HEAD fallback adds no declaration; see [matching rules](/docs/routing#limits).

Also, `path/2,3` encodes parameters into addresses; `prefix/2` adds a hosting prefix:

@snippet router_paths "Erlang shell · paths"

The final tuple matches the commented paths. Exit with `q().`. See [application path helpers](/docs/routing#paths). For a socket-free HTTP pipeline, `zev_web:compile(Routes, Middleware)` compiles routes and `zev_web:handle/2` runs requests; views are optional.

## HTML without a web framework {#html}

`zev_html` requires OTP 28+ and only `kernel` and `stdlib` at runtime. Install the [library dependency](/docs/html#add) in your own project and add `zev_html` to its runtime applications. No HTTP server or template engine is required.

From that project's folder, run `rebar3 shell` and paste:

@snippet html_shell "Erlang shell · constructors"

The final result is escaped UTF-8 HTML. Exit with `q().`. Constructors work without a header or parse transform. In a module, include `zev_html/include/zev_html.hrl` to use [element macros](/docs/html#use). They accept the same values. The header also enables [compiler checks](/docs/html#limits).

| Function | Result or requirement |
| --- | --- |
| `classes(Entries)` | Joins nonempty binary class groups and `{Classes, Include}` entries into a binary |
| `attrs(Entries)` | Builds an attribute map from `{Name, Value}` pairs and conditional `{Name, Value, Include}` triples; encodes ARIA booleans as text |
| `element(Tag, Children)` / `element(Tag, Attributes, Children)` | Element node; attributes are a map, children are nodes, binaries, or nested proper lists |
| `void(Tag)` / `void(Tag, Attributes)` | Standard void element, such as `br` or `input`; no children |
| `text(CharacterData)` | Explicit Unicode conversion, including character lists |
| `raw(TrustedHTML)` | Verbatim UTF-8 markup from byte iodata; no sanitization |
| `fragment(Children)` | Transparent group of siblings |
| `document(Children)` | Exactly one explicit `html` element after flattening; no implicit document structure |
| `normalize(Tree)` | Validated normalized tree |
| `render(Tree)` | Checks the complete tree and returns HTML `iodata()` |

Names accept developer-owned atoms or binaries. Generic constructors support custom HTML names, such as `~"note-card"`; they never create atoms from request data. Quoted keyword atoms such as `'div'` are only needed in direct Erlang calls; `?Div` handles that spelling.

Call `zev_html:normalize/1` before inspecting a hand-built tree. For example, a parent can keep an element whose tag you supplied as the atom `p`. After normalization the tag is the binary `~"p"`. Both `normalize/1` and `render/1` check nested values.

A normalized tree uses these terms.

```erlang
{text, UTF8Binary}
{element, LowercaseTagBinary, OrderedAttributes, ChildNodes}
{fragment, ChildNodes}
{document, HtmlNode}
{raw, TrustedUTF8Binary}
```

`OrderedAttributes` is a list of `{NameBinary, Value}` pairs, where `Value` is binary text or `true` for a present boolean attribute. Constructors sort map attributes; hand-built trees retain explicit pair order and reject duplicates. This is an in-process API, with no network or storage format guarantee. `children()`, `name()`, `attributes()`, `attribute_value()`, `ordered_attributes()`, `class_entry()`, `attribute_entry()`, and `path()` are also exported types.

Normalization flattens fragments, merges adjacent text, removes empty text, folds names to ASCII lowercase, changes CR/CRLF to LF, and replaces NUL with U+FFFD in ordinary text and attributes. Raw markup retains its bytes. A root fragment remains a fragment; repeated normalization has the same result. Hand-built trees are checked too.

Errors have the form `error({invalid_html, Reason, Path})`. Path entries identify `tag`, `document`, `{child, Index}` (starting at 1), `{attribute, Name}`, or `{class, Index}` for class-helper entries. Reasons include `invalid_class`, `invalid_classes`, `invalid_child`, `implicit_charlist`, `improper_children`, `invalid_name`, `invalid_attribute_name`, `invalid_attributes`, `invalid_text`, `invalid_raw`, `invalid_utf8`, `incomplete_utf8`, `invalid_document`, and `nested_document`; detailed reasons include `{duplicate_attribute, Name}`, `{invalid_boolean_attribute, Name}`, `{invalid_attribute_value, Name}`, `{not_void, Tag}`, `{void_children, Tag}`, `{text_only, Tag}`, `{unsupported_element, Tag}`, and `{unsafe_raw_text, Tag, Hazard}`. An invalid attribute name points to the containing element because no valid attribute name is available. Hazards are `closing_tag`, `comment_open`, or `opening_tag`.

The generated macro surface covers documents, common sections and headings, lists, forms, tables, images, and details. It deliberately omits specialized or unsupported HTML and namespace modeling. `iframe`, `noembed`, `noframes`, and `xmp` remain available through generic constructors with raw-text checks. See [serialization limits](/docs/html#limits).

### Conditional classes and attributes {#html-attributes}

From your project's `rebar3 shell`, paste this example. The button is disabled while saving, carries an explicit collapsed state, and includes the help reference only when requested:

@snippet html_attributes "Erlang shell · classes and attributes"

The result should match the comment. Exit with `q().`. Pass the same `ControlAttrs` map to `?Button(ControlAttrs, ~"Details")` in a module using the HTML header. These helpers calculate attributes; application code owns the interaction and the referenced `details`/`help` elements.

`classes/1` accepts a proper, flat list of UTF-8 binaries or `{Binary, Boolean}` pairs. It joins included nonempty groups with one space, preserves order, duplicates, and whitespace within each group, and returns an empty binary when nothing is included. Pairs with `false` are excluded before value validation; included groups must be valid UTF-8 binaries, and conditions must be booleans. Compose helpers by including the binary returned by another `classes/1` call. Escaping happens later during HTML rendering.

`attrs/1` accepts a proper list of pairs and conditional triples. A triple with `false` is excluded before name/value validation; other conditions must be booleans. Selected entries follow the ordinary attribute checks: names become lowercase binary keys, `undefined` and false HTML boolean attributes are omitted, and duplicate selected names are errors even if one value is `undefined`. Mutually exclusive triples may use the same name. An empty input returns an empty map.

For `aria-*` names, `attrs/1` converts booleans to `~"true"` and `~"false"`; it preserves binary states such as `~"mixed"` and omits `undefined`. An explicit [ARIA expanded state](https://www.w3.org/TR/wai-aria-1.2/#aria-expanded) of `false` differs from an absent attribute. The helper encodes values; it does not validate ARIA vocabulary or whether a role supports an attribute. Data attributes still need binaries. Direct attribute maps retain their existing rules and require binary ARIA values.
