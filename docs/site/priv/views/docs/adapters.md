An **adapter** lets you change how Ze'ev renders pages or stores data while keeping the same application code for common operations. For example, `zev_store:get/3` can read a record from SQLite or PostgreSQL. Each database has its own adapter module.

## Understand the contract {#idea}

Erlang calls a required set of functions a **behaviour**. An adapter declares one, such as `-behaviour(zev_store_adapter).`; the compiler warns about missing required functions.

<details class="explainer"><summary>What is a callback?</summary><p>A callback is a function the library calls. Your page calls <code>zev_store:get/3</code>; the data library checks arguments, then calls the adapter's <code>execute/4</code>. See <a href="/docs/erlang-basics#functions">reading Erlang functions</a>.</p></details>

### Available adapters {#where}

<div class="table-scroll" tabindex="0" role="region" aria-label="Adapter behaviours"><table><thead><tr><th>Job</th><th>Behaviour</th><th>Supplied modules</th></tr></thead><tbody>
<tr><td>Rendering</td><td><code>zev_renderer</code></td><td><code>zev_mustache</code>, <code>zev_markdown</code>, <code>zev_content</code></td></tr>
<tr><td>Sessions</td><td><code>zev_session_store</code></td><td><code>zev_session_memory</code>, <code>zev_session_mnesia</code>, <a href="/docs/sessions#redis"><code>zev_session_redis</code></a> (source preview)</td></tr>
<tr><td>Records</td><td><code>zev_store_adapter</code></td><td><code>zev_sqlite</code>, <code>zev_postgres</code></td></tr>
</tbody></table></div>

Mustache is the initial renderer. Enabled sessions default to memory. Generated resources use SQLite.

## Choose an adapter {#choose}

For sessions, a **store** pairs an adapter module with its reference: `{Module, Reference}`. The reference tells that adapter which data to use. For example:

<div class="code-block"><div class="code-label">Inside sessions configuration</div><pre tabindex="0"><code>store =&gt; {zev_session_mnesia, my_sessions}</code></pre></div>

Follow [durable session setup](/docs/durable-sessions#install) to install and supervise it. Pass the record store explicitly to `zev_store` calls.

Renderers use a name and options:

<div class="code-block"><div class="code-label">Inside config/0</div><pre tabindex="0"><code>views =&gt; #{engines =&gt; #{markdown =&gt; {zev_markdown, #{}}}}</code></pre></div>

A page selects `#{engine => markdown}` in `zev_view:template/3`. Follow [Markdown setup](/docs/markdown#add) for a complete example. `views => #{engine => Name}` changes the default.

### Keep records in one SQLite file {#sqlite}

In an app directory, run `bin/zev add data`. It adds `zev_store` and `zev_sqlite`. Build with a C compiler installed. [Data stores](/docs/state) shows the model, supervised connection and explicit setup.

SQLite uses a table per model, with typed columns and foreign keys. Call `zev_store:temporary(Models, Fun)` to run a test on a fresh database in memory. Use [PostgreSQL](/docs/postgresql) to share a database between servers.

## Change implementations {#swap}

Install the new [library](/docs/libraries#install), configure it, and start any workers through [children/0](/docs/how-it-works#children). Rewrite template files when changing formats. Existing records and sessions are not copied automatically; plan their transfer separately.

### Check adapter guarantees {#rules}

Adapters must return the behaviour's result shapes. Renderers escape visitor text. Stores report unsupported operations and outages; Ze'ev does not switch stores silently. Session stores check versions and commit completely or not at all, preventing lost updates. See [data failures](/docs/models#use) and [session failures](/docs/sessions#limits).

## Implement an adapter {#write}

Start with the behaviour and its closest supplied implementation, and use the shared contract tests where they exist.

### A renderer {#renderer}

A renderer implements the `render/3` callback defined by `zev_renderer`. Optional `prepare/2` loads its files up front and `metadata/2` supplies layout defaults such as a title. [Content collections](/docs/content-collections) require both `prepare/2` and `templates/1` to discover articles. The example below wraps a function that turns a binary into HTML.

@snippet custom_markup_adapter "src/garden_markup.erl"

Register it in `views.engines` as `markdown => {garden_markup, #{extension => ~".md", convert => fun your_converter:to_html/1}}`. Replace `your_converter:to_html/1` with your chosen function and add its library to your dependencies. Your converter owns escaping and size limits. Follow the [Markdown example](/docs/markdown#use) to serve `priv/views/articles/welcome.md` with that engine. Ze'ev runs the converter at startup and on resource reload. Requests reuse the resulting HTML.

### A data store or session store {#stores}

An adapter implements `zev_store_adapter`. Each connection has an owner. The adapter translates validated operations into database calls and returns Erlang values. It must compare revisions within the write, preserve the declared ordering and undo failed transactions. See the contract in `zev_store_adapter` and the lending tests in `apps/zev_sqlite/test/`.

For [scoped stores](/docs/records#scope), implement `supports_scope/0` and return `true` only if the adapter enforces every restriction, including those on joined records in summaries. Check `h(zev_store_adapter).` in the Erlang shell for the full callback list.

Session stores implement `zev_session_store`. See [session effects](/docs/sessions#limits).

### When a function is enough {#not-adapters}

Middleware, handlers, and layout `render/1` functions need no adapter behaviour. The web server currently uses Cowboy. Plain request and response maps let tests call `zev_web:handle/2` without starting it.
