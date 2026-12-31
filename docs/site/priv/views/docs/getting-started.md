Build a page that greets a visitor by name, test it, and see it update when you save. First, check that `zev --version` prints a version. If it fails, follow [Installation](/docs/installation).

For a site with one application module and a shared layout, try [A small site](/docs/small-sites).

## 1. Create your app {#create}

In a terminal, go to your projects folder. Choose a location where `fieldnotes/` does not already exist.

<div class="code-block terminal"><div class="code-label">Terminal · your projects folder</div><pre tabindex="0"><code>zev new fieldnotes</code></pre></div>

This creates your app in `fieldnotes/` and includes optional `zev-app` guidance for Codex and Claude Code. Use `zev new fieldnotes --skills none` to skip it, or `--skills codex` or `--skills claude` to choose one. See [Work with an assistant](/docs/development#skills) for discovery and use.

## 2. Enter its folder {#enter}

<div class="code-block terminal"><div class="code-label">Terminal</div><pre tabindex="0"><code>cd fieldnotes</code></pre></div>

Run the remaining commands from this folder. The installed `zev` command hands project commands to `bin/zev`, which uses the version selected in `rebar.config`.

## 3. Start the app {#run}

<div class="code-block terminal"><div class="code-label">Terminal · fieldnotes</div><pre tabindex="0"><code>zev server --port 4000</code></pre></div>

The first run downloads libraries. When the terminal prints the startup address, open [http://127.0.0.1:4000/](http://127.0.0.1:4000/). Look for **Welcome to fieldnotes**.

<details class="explainer"><summary>Which terminal prompt am I using?</summary><p>The server opens the Erlang shell, where you can run Erlang expressions. Its prompt looks like <code>1&gt;</code>. Type <code>q().</code> and press Enter to stop the server and return to your normal terminal before running another <code>zev</code> command. Include the full stop; omit the prompt.</p></details>

## 4. Add a page {#page}

At the Erlang prompt, type `q().` and press Enter. Back at your normal terminal prompt, generate the page.

<div class="code-block terminal"><div class="code-label">Terminal · fieldnotes</div><pre tabindex="0"><code>zev generate page hello --path /hello/:name</code></pre></div>

This creates an Erlang file, an HTML template and a test. In `src/fieldnotes.erl` it adds a [route](/docs/glossary#route) connecting the page to `/hello/:name`. In `/hello/Ada`, `:name` takes the value `Ada`.

## 5. Make the page yours {#personalize}

Open `fieldnotes/` in your editor. Replace the contents of each of the three generated files below. Start with the page module.

@snippet hello_page "src/fieldnotes_hello_page.erl · Erlang"

<details class="explainer"><summary>Reading the Erlang code</summary><p>A module is a file of related functions. <code>get/1</code> names a function taking one argument. Here it reads the name from the request and returns data to render. <code>render/1</code> chooses the template. See <a href="/docs/erlang-basics">Just enough Erlang</a> for the punctuation and value types.</p></details>

Next, edit the template.

@snippet hello_template "priv/views/hello.mustache · Mustache + HTML"

A template is HTML with placeholders. Mustache replaces `{{data.name}}` with the name supplied by your page, escaping special characters so the browser displays them as text.

Finally, change the test to check both the HTTP status and the greeting.

@snippet test "test/fieldnotes_hello_page_tests.erl · Erlang test"

## 6. Test and open your page {#test}

<div class="code-block terminal"><div class="code-label">Terminal · fieldnotes</div><pre tabindex="0"><code>zev test</code></pre></div>

Expect all tests to pass. Then start the server again.

<div class="code-block terminal"><div class="code-label">Terminal · fieldnotes</div><pre tabindex="0"><code>zev server --port 4000</code></pre></div>

Open [http://127.0.0.1:4000/hello/Ada](http://127.0.0.1:4000/hello/Ada). You should see **Hello, Ada.** Try your own name in the address.

In `priv/views/hello.mustache`, change `Hello` to `Welcome` and save. The browser refreshes to show the new greeting. Restore `Hello` and save again so the test still passes.

## 7. Stop the server {#stop}

Enter this at the Erlang prompt in the server terminal.

<div class="code-block"><div class="code-label">Erlang shell</div><pre tabindex="0"><code>q().</code></pre></div>

Press Enter. The server stops and your normal terminal prompt returns.

## 8. Find your way around the project {#structure}

Your app's files are organized by purpose. The generated app selects `priv/views/layouts/site.mustache` directly in `src/fieldnotes.erl`. See [Shared layouts](/docs/layouts#add) for both template and module layouts.

@snippet tree "Your project"

<details class="explainer"><summary>What belongs in Git?</summary><p>Keep your source files and <code>rebar.lock</code>, which records exact library versions. The generated <code>.gitignore</code> excludes downloaded libraries and built files in <code>_build/</code>.</p></details>

Try the same greeting with [`zev:get` and the route helpers](/docs/routing#route-helpers), or continue with [Development](/docs/development).

Ready for a longer journey? [Start the Fieldnotes tutorial](/docs/fieldnotes-start) in a **fresh folder** to grow one app through shared pages, live updates, forms, two saved resources, sessions, styles and packaging. Its first chapter checks the installed CLI and keeps the matching generated dependencies.

## Another app: a static site {#static-site}

Publish finished HTML files with no Erlang running on the host. Write Markdown pages using [content collections](/docs/content-collections), then [export them](/docs/static-export) and publish the folder, for example on GitHub Pages.

## Another app: a JSON API {#api}

A [handler](/docs/glossary#handler) can return [JSON](/docs/glossary#json) data instead of HTML. For example, the documentation site uses `zev_http:json/1` in its health handler.

<div class="code-block"><div class="code-label">A JSON handler <span>Complete function</span></div><pre tabindex="0"><code>health(_Ctx) -&gt; zev_http:json(#{status =&gt; &lt;&lt;"ok"&gt;&gt;}).</code></pre></div>

The documentation site's `/health` route returns `{"status":"ok"}`. See [Routing](/docs/routing#responses) for other responses and [Sessions](/docs/sessions#use) for browser JavaScript requests.
