Each entry explains a term the way these guides use it.

## Web basics {#web}

<dl>
<dt id="request">Request</dt><dd>A message from a browser or program to your app. It includes a method such as GET or POST, a path such as <code>/members</code>, headers, and sometimes a body.</dd>
<dt id="response">Response</dt><dd>A message your app sends back. It includes a <a href="#status">status</a>, headers, and sometimes a body such as HTML or JSON.</dd>
<dt id="status">Status code</dt><dd>A number at the start of a response that says how it went. <code>200</code> means success, <code>303</code> asks the browser to load another address, <code>404</code> means not found.</dd>
<dt id="path">Path</dt><dd>The part of an address that identifies a location on the site. In <code>/members/1?tab=books</code>, the path is <code>/members/1</code>.</dd>
<dt id="query-string">Query string</dt><dd>Options added to an address after <code>?</code>, such as <code>?q=Ada</code>. See <a href="/docs/routing#query-strings">Query strings &amp; search</a>.</dd>
<dt id="json">JSON</dt><dd>A text format for data, such as <code>{"name":"Ada"}</code>. Browser scripts and other programs read it easily.</dd>
<dt id="cookie">Cookie</dt><dd>A small value the browser stores and sends back with each request to the same site. Ze'ev uses one to find a visitor's <a href="#session">session</a>.</dd>
<dt id="origin">Origin</dt><dd>The scheme, domain, and port of an address, such as <code>https://example.com</code>. Browsers limit what one origin can do to another.</dd>
<dt id="csrf">CSRF</dt><dd>Cross-site request forgery occurs when another site tricks a browser into sending an unwanted request to your app. On protected routes, <code>zev_csrf</code> checks the origin and a session-specific token on submissions.</dd>
<dt id="cors">CORS</dt><dd>Cross-origin resource sharing uses response headers to let a frontend on another <a href="#origin">origin</a> read your API's answers.</dd>
<dt id="https">HTTPS</dt><dd>HTTP with encryption, so others on the network cannot read or change requests. See <a href="/docs/https-deployment">HTTPS</a>.</dd>
<dt id="tls">TLS</dt><dd>Encryption and certificate checks for a network connection, including HTTPS and PostgreSQL.</dd>
<dt id="ca">Certificate authority (CA)</dt><dd>A trusted issuer whose certificates let your app verify the server it connects to.</dd>
<dt id="live-component">Live component</dt><dd>A part of an ordinary page that an Erlang process updates independently while the browser stays connected. See <a href="/docs/live-components#components">Live components</a>.</dd>
<dt id="websocket">WebSocket</dt><dd>A connection that lets either side send messages after the initial HTTP handshake.</dd>
<dt id="channel">Channel</dt><dd>An authorized subscription to a topic, such as a board, that can also accept commands and return results. See <a href="/docs/channels">Channels and WebSocket</a>.</dd>
<dt id="grant">Grant</dt><dd>A server record of what a user can access. A fresh reference lets the app distinguish current permission from an earlier one. See <a href="/docs/channels#grants">Recheck access when permissions change</a>.</dd>
<dt id="sse">Server-sent events (SSE)</dt><dd>A connection the server keeps open to push updates to a page. Development reload uses it.</dd>
</dl>

## Erlang {#erlang}

<dl>
<dt id="module">Module</dt><dd>One <code>.erl</code> file of Erlang code. Its name matches the file name.</dd>
<dt id="macro">Macro</dt><dd>A named piece of source code expanded before compilation. For example, the HTML macro <code>?P(Text)</code> expands to a call to <code>zev_html:element/2</code> that builds a paragraph.</dd>
<dt id="parse-transform">Parse transform</dt><dd>A compiler extension that can inspect or change parsed Erlang code. The <a href="/docs/html#limits">HTML library</a> uses one to report mistakes, such as a discarded heading, without changing the expressions.</dd>
<dt id="iodata">iodata</dt><dd>A binary or a nested list of bytes and binaries. Erlang can send these pieces together without first copying them into one large binary.</dd>
<dt id="atom">Atom</dt><dd>A constant name such as <code>ok</code> or <code>get</code>.</dd>
<dt id="binary">Binary</dt><dd>Text or bytes, written <code>&lt;&lt;"Ada"&gt;&gt;</code>. Ze'ev uses binaries for request and response text.</dd>
<dt id="sigil">Sigil</dt><dd>A prefix that selects how Erlang reads a text literal. For example, <code>~"Ada"</code> creates UTF-8 binary text, and <code>~B</code> keeps binary content verbatim. See <a href="/docs/erlang-basics#vocabulary">text literals</a>.</dd>
<dt id="map">Map</dt><dd>A collection of named values, written <code>#{name =&gt; &lt;&lt;"Ada"&gt;&gt;}</code>.</dd>
<dt id="tuple">Tuple</dt><dd>A fixed group of values, written <code>{ok, Value}</code>.</dd>
<dt id="pattern-matching">Pattern matching</dt><dd>Checking a value's shape and naming its parts at the same time, as in <code>{ok, Query} = ...</code>. See <a href="/docs/erlang-basics#matching">Just enough Erlang</a>.</dd>
<dt id="monitor">Monitor</dt><dd>An Erlang process can watch another process and receive a <code>DOWN</code> message when it exits. <a href="/docs/live-components#shared">Connection presence</a> uses monitors to notice departures.</dd>
<dt id="topic">Topic</dt><dd>An Erlang value that names a set of related updates. Publishing to a topic wakes local processes watching it. Each reader then fetches the latest data.</dd>
<dt id="process">Process</dt><dd>A lightweight, isolated unit of work inside Erlang. Each request runs in its own process.</dd>
<dt id="mailbox">Mailbox</dt><dd>The messages waiting for one Erlang process to handle. A process can send itself a message to run work after earlier messages.</dd>
<dt id="ets">ETS</dt><dd>Erlang Term Storage. In-memory tables that processes on the same Erlang node can share. See <a href="/docs/channels#snapshots">Share a snapshot with the right readers</a>.</dd>
<dt id="supervisor">Supervisor</dt><dd>A process that starts other processes and restarts them if they crash.</dd>
<dt id="otp">OTP</dt><dd>The standard libraries and conventions that ship with Erlang, including supervisors, applications, and releases.</dd>
<dt id="application">Application</dt><dd>In OTP, a named bundle of modules that starts and stops as a unit. Your app and each Ze'ev library are applications.</dd>
<dt id="rebar3">rebar3</dt><dd>Erlang's build tool. It downloads libraries, compiles code, runs tests, and builds releases.</dd>
<dt id="release">Release</dt><dd>A packaged copy of your app, its dependencies and the Erlang runtime for a compatible server. Provide configuration and persistent data separately. See <a href="/docs/releases">Package a release</a>.</dd>
<dt id="mnesia">Mnesia</dt><dd>A database built into Erlang. Ze'ev uses it for durable sessions on a single server.</dd>
<dt id="postgresql">PostgreSQL</dt><dd>A separate SQL database server. The optional <a href="/docs/postgresql">PostgreSQL adapter</a> connects it to Ze'ev data operations.</dd>
<dt id="database-schema">Database schema</dt><dd>The structure of a database, including its tables and columns. In PostgreSQL, a schema also names a group of tables. For example, <code>app.members</code> is the table <code>members</code> in the schema <code>app</code>.</dd>
<dt id="migration">Migration</dt><dd>An operator-run, versioned change to database tables or stored data.</dd>
<dt id="connection-pool">Connection pool</dt><dd>A fixed set of database connections borrowed by operations and returned for reuse.</dd>
<dt id="transaction">Transaction</dt><dd>A group of database operations committed together, or rolled back so none of their changes remain.</dd>
</dl>

## Ze'ev {#zev}

<dl>
<dt id="skill">Skill</dt><dd>Instructions and supporting files an assistant can load for a task. The optional <code>zev-app</code> skill explains working in a Ze'ev app. See <a href="/docs/development#skills">the assistant workflow</a>.</dd>
<dt id="route">Route</dt><dd>A rule connecting a method and path to a <a href="#handler">handler</a>, such as <code>{get, &lt;&lt;"/members"&gt;&gt;, Handler}</code>.</dd>
<dt id="handler">Handler</dt><dd>The function that answers a matched request and returns a <a href="#response">response</a>.</dd>
<dt id="context">Context</dt><dd>The map passed to handlers and middleware, usually named <code>Ctx</code>. It holds the request, route parameters, and values added along the way.</dd>
<dt id="middleware">Middleware</dt><dd>A function that can pass the <a href="#context">context</a> to the next step, change the response on the way back or respond immediately. For example, it can reject an expired session before the handler runs. See <a href="/docs/middleware">Middleware</a>.</dd>
<dt id="page-module">Page module</dt><dd>A module that exports <code>render/1</code> and one or more actions. An action such as <code>get/1</code> or <code>show/1</code> can supply data for rendering or return a response directly.</dd>
<dt id="template">Template</dt><dd>A file of HTML with placeholders, such as <code>&#123;&#123;data.name&#125;&#125;</code>, that a page fills in.</dd>
<dt id="mustache">Mustache</dt><dd>Ze'ev's default template language. It combines HTML with tags such as <code>&#123;&#123;name&#125;&#125;</code> for a value and <code>&#123;&#123;#items&#125;&#125;…&#123;&#123;/items&#125;&#125;</code> for a repeated section.</dd>
<dt id="html-tree">HTML tree</dt><dd>Erlang data describing elements, attributes, and their nested children. The optional HTML library checks this data and converts it into HTML. See <a href="/docs/html">Author HTML with Erlang</a>.</dd>
<dt id="partial">Partial</dt><dd>A small template included inside another, such as a card repeated in a list.</dd>
<dt id="layout">Layout</dt><dd>A template or module that wraps page content with shared parts such as a header and footer.</dd>
<dt id="engine">Engine</dt><dd>The library that renders a template format. Ze'ev includes Mustache and Markdown engines.</dd>
<dt id="adapter">Adapter</dt><dd>A module that connects a Ze'ev library to a specific tool, such as a database or template format, so you can replace one without changing your pages. See <a href="/docs/adapters">Adapter pattern</a>.</dd>
<dt id="resource">Resource</dt><dd>A kind of saved record, such as a member, with named fields and validation rules.</dd>
<dt id="revision">Revision</dt><dd>A value identifying the version of a saved record you read. Submitting it with an edit lets the app detect a competing save. See <a href="/docs/fieldnotes-records#compare-versions">Compare two versions</a>.</dd>
<dt id="scoped-store">Scoped store</dt><dd>A database handle that limits which records the application can read and change through it. See <a href="/docs/records#scope">private records</a>.</dd>
<dt id="session">Session</dt><dd>Information the server remembers about one visitor between requests, found through a <a href="#cookie">cookie</a>.</dd>
<dt id="asset">Asset</dt><dd>A file the browser loads, such as a stylesheet, script, image or font.</dd>
<dt id="static-export">Static export</dt><dd>Rendering pages ahead of time into plain files that any web host can serve.</dd>
</dl>
