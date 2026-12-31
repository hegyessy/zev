Read a Ze'ev page and try the Erlang expressions it uses. Start with the greeting from [Your first app](/docs/getting-started). Return here when a symbol is unfamiliar.

## Read a page {#functions}

Open `src/fieldnotes_hello_page.erl` in `fieldnotes/`. This page displays the name captured from `/hello/Ada`.

@snippet hello_page "src/fieldnotes_hello_page.erl"

<ol>
<li><code>-module(...).</code> names the file's group of functions, its <strong>module</strong>. The name matches the filename.</li>
<li><code>-behaviour(zev_page).</code> declares the functions Ze'ev expects, called <strong>callbacks</strong>.</li>
<li><code>-export([get/1, render/1]).</code> makes those functions callable from other modules. <code>/1</code> means one input.</li>
<li><code>get</code> matches the outer map key <code>params</code> and the inner binary key <code>&lt;&lt;"name"&gt;&gt;</code>. The variable <code>Name</code> gets the value <code>&lt;&lt;"Ada"&gt;&gt;</code>. <code>{render, Data}</code> asks to render with the supplied values.</li>
<li><code>render</code> calls <code>zev_view:template</code>, selecting <code>priv/views/hello.mustache</code>.</li>
</ol>

<details class="explainer"><summary>Functions and punctuation</summary><p>A function takes inputs and returns a result. <code>-&gt;</code> begins its work. Commas separate steps, and the last step supplies the result. Semicolons separate alternatives. A full stop ends a function definition or shell expression. The input count is called arity. For example, <code>text/1</code> and <code>text/2</code> are different functions. Unexported functions are private.</p></details>

## Read the symbols {#vocabulary}

Use this table to identify values in examples. Ze'ev uses binary text for HTTP values and atoms for fixed code labels.

<div class="table-wrap"><table><thead><tr><th>Symbol</th><th>Meaning</th></tr></thead><tbody>
<tr><td><code>Name</code>, <code>Ctx</code></td><td>Variables start uppercase or with underscore. Ctx names the request context.</td></tr>
<tr><td><code>ok</code>, <code>render</code></td><td>An <strong>atom</strong> is a fixed label.</td></tr>
<tr><td><code>&lt;&lt;"Ada"&gt;&gt;</code></td><td>A <strong>binary</strong> holds bytes, including text.</td></tr>
<tr><td><code>~"Ada"</code></td><td>This <a href="/docs/glossary#sigil">sigil</a> is shorthand for UTF-8 binary text.</td></tr>
<tr><td><code>{render, Data}</code></td><td>A <strong>tuple</strong> groups a fixed number of values.</td></tr>
<tr><td><code>[First, Second]</code></td><td>A list.</td></tr>
<tr><td><code>#{name =&gt; Name}</code></td><td>A <strong>map</strong> stores values by key. Here the key is <code>name</code> and its value is <code>Name</code>.</td></tr>
<tr><td><code>#{name := Name}</code></td><td>A map pattern reading name into Name.</td></tr>
<tr><td><code>%</code></td><td>A comment through the line's end.</td></tr>
</tbody></table></div>

<details class="explainer"><summary>Readable text literals</summary>
<p>On Erlang/OTP 28+, <code>~"Café"</code> creates the same UTF-8 binary as <code>&lt;&lt;"Café"/utf8&gt;&gt;</code>. <code>~B</code> keeps binary content verbatim, so <code>~B'&lt;p class="greeting"&gt;'</code> needs no escaped quotes. <code>~S</code> keeps verbatim text as a character list, useful for regular expressions. Choose a closing delimiter absent from the content.</p>
<p>Triple-quoted <code>~"""</code> text is also verbatim and can span lines. Closing-delimiter indentation is stripped, and the final content newline is omitted. Keep bit syntax for raw bytes and binary prefix patterns, and escape dynamic HTML values with <code>zev_view:escape/1</code>.</p>
</details>

<details class="explainer"><summary>Text keys and function values</summary><p><code>name</code> and <code>&lt;&lt;"name"&gt;&gt;</code> are different keys. Follow the example's form. Plain <code>"Ada"</code> is a character list. Keep HTTP text as binaries and never create atoms from arbitrary input.</p><p><code>fun fieldnotes_hello_page:get/1</code> names a function without calling it. <code>fun(Ctx) -&gt; ... end</code> writes one inline. <code>_Ctx</code> marks an unused input. <code>_</code> ignores a value.</p></details>

## Read and update values {#matching}

From `fieldnotes/`, run `zev server` if the app is stopped. At the numbered Erlang prompt, enter each expression through its full stop. You can skip lines beginning with `%`.

@snippet matching "Erlang shell"

The first line creates `User`. The next reads its name into `Name`. Typing `Name.` shows `<<"Ada">>`. Compare `User.` and `Updated.` at the prompt. The original team is still `<<"Research">>`. The update created a new map with the team `<<"Engineering">>`.

<details class="explainer"><summary>Matching and alternatives</summary><p>With <code>=</code>, an unbound variable receives a value. A bound variable must equal it. If <code>Name</code> already has another value, type <code>f(Name).</code> in the shell to forget that binding and retry. Map patterns mention only needed keys. In updates, <code>=&gt;</code> adds or replaces a key. <code>:=</code> requires an existing key. <code>case Value of ... end</code> chooses the first matching alternative, such as success or error.</p></details>

### Stop at the first failed match {#maybe}

Use `maybe` when each step needs the previous one to succeed. Read `Pattern ?= Expression` as “check the result against this pattern and continue if it matches.” On a mismatch, Erlang skips the remaining steps and sends the result to `else`. Without `else`, the whole expression returns that result.

Try this in the same shell, keeping `User` from the previous example. `maps:find/2` returns `{ok, Value}` for a key it finds and `error` for a missing key.

@snippet matching_maybe "Erlang shell"

Expect `{{<<"Ada">>, <<"Research">>}, incomplete, incomplete}`. Ada has both fields. Sam has no team. The empty map has no name, so Erlang skips the team lookup. Both failures use the same `else` clause.

To stop the server, enter `q().` at the Erlang prompt.

See [how the private todo page checks ownership](/docs/private-todos#authorize) before allowing an edit.

Continue with [routing](/docs/routing) or [processes and supervision](/docs/how-it-works#processes).
