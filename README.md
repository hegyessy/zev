# Ze'ev

A modular web framework for Erlang, built to be easy to read and use.
Explicit routes, ordinary functions and modules, composable middleware, and an
optional view layer, with useful defaults and a development CLI.

**Early development.** APIs can change between minor releases.
The project is called **Ze'ev**. Commands, Erlang modules and package names use
**`zev`**. During the [0.x series](https://hegyessy.github.io/zev-docs/docs/versioning/),
patches carry compatible fixes. Minor releases can include breaking changes.

## Where to start

| I want to… | Start here |
| --- | --- |
| Run my first app | [Install Ze'ev and add a page](#scaffold-an-application) |
| Learn Erlang while building an app | [Build Fieldnotes in eight chapters](https://hegyessy.github.io/zev-docs/docs/fieldnotes-start/) |
| Publish a site | [Start with one module](https://hegyessy.github.io/zev-docs/docs/small-sites/), [publish articles](https://hegyessy.github.io/zev-docs/docs/content-collections/) or [export static files](https://hegyessy.github.io/zev-docs/docs/static-export/) |
| Connect a URL to a page or form | [Use `zev:get`](https://hegyessy.github.io/zev-docs/docs/routing/#route-helpers), [handle a form with `zev:post`](https://hegyessy.github.io/zev-docs/docs/routing/#post) or [build links with path helpers](https://hegyessy.github.io/zev-docs/docs/routing/#paths) |
| Share changes and presence across servers | [Run the standalone and combined examples](examples/peers/README.md) · [Test two servers](experiments/cluster/README.md) |
| Connect app and game clients | [Channels and WebSocket protocol](docs/site/priv/views/docs/channels.md) · [Run the source examples](experiments/channels/README.md) |
| Build interactive pages | [Write HTML in Erlang](https://hegyessy.github.io/zev-docs/docs/html/), [give form feedback](https://hegyessy.github.io/zev-docs/docs/forms/) or [add Live components](https://hegyessy.github.io/zev-docs/docs/live-components/) |
| Share updates between tabs | [Try the concurrency examples in this checkout](experiments/commons/README.md#choosing-the-pieces) or [test concurrent sessions](docs/contributing/documentation.md#test-concurrent-live-sessions) |
| Save data for signed-in users | [Choose a store](https://hegyessy.github.io/zev-docs/docs/state/), [build private todos](https://hegyessy.github.io/zev-docs/docs/private-todos/) or [generate a Supabase app](https://hegyessy.github.io/zev-docs/docs/supabase/) |
| Use one library in an existing project | [Install the router](#install-one-library) or [compare the packages](#package-boundaries) |

[Browse all guides](https://hegyessy.github.io/zev-docs/),
[run them locally](#run-the-documentation-app) or
[upgrade an existing app](#upgrade-an-app).

<a id="scaffold-an-application"></a>

## Create your first app

### 1. Install Ze'ev

On macOS, install [Homebrew](https://brew.sh/) if you do not already have it.
Homebrew will install Erlang and rebar3 along with Ze'ev. Framework
checkouts, generated apps, and all standalone libraries require Erlang/OTP 28
or newer.

Run these commands in your terminal. The first adds our installation source;
you only need to do that once:

```sh
brew tap hegyessy/tap
brew install hegyessy/tap/zev
zev --version
```

The last command should print the installed version.

<details>
<summary>What did I install?</summary>

`zev` creates and runs your projects. Erlang runs your code, and rebar3 downloads
libraries, builds your app, and runs tests. A “tap” is an additional source of
software for Homebrew. Inside an app, `zev` uses that project's own CLI version.

</details>

### 2. Create your app

In a terminal, open the folder where you keep your projects and run:

```sh
zev new fieldnotes
```

### 3. Enter its folder

```sh
cd fieldnotes
```

Run the remaining commands from inside `fieldnotes/`.

### 4. Start the app

```sh
zev server --port 4000
```

The first run downloads the libraries your app needs. When the startup URL
appears, open **http://127.0.0.1:4000/** to see your welcome page.
Keep the terminal open while using the app.

To stop the server, type `q().` (including the full stop) and press Enter.
This returns you from the Erlang shell to your normal terminal.

### 5. Add a page

Stop the server first, then run these commands in your normal terminal:

```sh
zev generate page members/show --path /members/:id
zev test
zev server --port 4000
```

The tests should pass. Open **http://127.0.0.1:4000/members/ada** to see your
new page. The command created these files for you:

| File | What to edit |
| --- | --- |
| `src/fieldnotes_members_show_page.erl` | How the page handles a request |
| `priv/views/members/show.mustache` | The page's HTML |
| `test/fieldnotes_members_show_page_tests.erl` | Checks for the page's behavior |

Save a template edit to see the browser refresh automatically.
For a page that greets each visitor by name, follow
[Your first app](https://hegyessy.github.io/zev-docs/docs/getting-started/) in a fresh folder.

<details>
<summary>Which generated files should I save in Git?</summary>

Include `rebar.lock` with your app's source files. It records the exact library
versions your app uses. The generated `.gitignore` already excludes `_build/`,
which contains downloaded libraries and built files.

</details>

### 6. Stop the server

Go back to the terminal where `zev server` is running. At the Erlang prompt
(such as `1>`), type this and press Enter:

```erlang
q().
```

Include the final full stop. The server stops and your normal terminal prompt
returns. You can now run commands such as `zev test` or close the terminal.
To start the app again, run `zev server --port 4000` from the project folder.

### Preview other generators

At the terminal prompt in `fieldnotes/`, try any of these commands.
Each shows which files would change and leaves your app as it is.

```sh
zev g route health --path /health --dry-run
zev g template cards/member --dry-run
zev g model team name:text active:boolean --dry-run
zev g resource book title:text year:nullable_integer --path /books --dry-run
```

To apply a plan, repeat that command without `--dry-run`. For a model or
resource, read the generated `docs/generated/NAME.md` before running the app.
It explains the dependencies and database setup. A resource also includes
browser forms protected by sessions and CSRF. See the
[CLI guide](https://hegyessy.github.io/zev-docs/docs/cli/) for field types and options.

### 7. Find your way around the project

Open the **whole project folder** in your editor. Everyday development includes
Erlang code in `src/`, HTML templates in `priv/views/`, and styles and browser
JavaScript in `priv/static/`.

Tailwind CSS integration is optional.
See the [Tailwind guide](https://hegyessy.github.io/zev-docs/docs/tailwind/) for setup,
class discovery, Git-ignored outputs, and release builds.

```text
fieldnotes/
  src/                 Erlang code: routes, page handlers, and app logic
  priv/
    views/             HTML templates
      layouts/         Shared page HTML, such as the header and footer
    static/            CSS, browser JavaScript, images, and fonts
  test/                Automated checks for your app
  Dockerfile           Linux release build and non-root runtime
  .dockerignore        Files excluded from the image build context
  config/vm.args       Stable localhost identity for the packaged release
  config/cookie.sh     Creates the release's private control cookie
  bin/zev              This project's copy of the Ze'ev command
  rebar.config         Library versions and build settings
  rebar.lock           Exact downloaded versions; keep this in Git
  .zev                 Project name used by Ze'ev
  _build/              Downloaded libraries and built files; leave these alone
```

For example, to change the welcome page:

- Edit `priv/views/home.mustache` for its HTML.
- Edit `priv/static/site.css` for its appearance.
- Edit `src/fieldnotes_home_page.erl` for the data sent to the template.
- Edit `test/fieldnotes_home_page_tests.erl` for checks of its behavior.

`priv` is Erlang's conventional folder for supporting files. Files in
`priv/static/` are served to the browser; templates in `priv/views/` are used
by the server to produce HTML. You can add JavaScript, image, and font files
to `priv/static/` as you need them.

The **Static assets** page shows how a styled card, an image, a working
button and an optional web font reach an app created with `zev new`. In the [documentation app](#run-the-documentation-app), open
**http://127.0.0.1:8080/docs/static-assets**. For optional CSS processing and release
build hooks, continue with **http://127.0.0.1:8080/docs/asset-build**.
The [page behavior guide](https://hegyessy.github.io/zev-docs/docs/page-behavior/)
adds a module to one page with `zev g page --script`; the optional
[fingerprinted asset guide](https://hegyessy.github.io/zev-docs/docs/asset-manifests/) covers
verified build URLs, deployment, and retention for older pages.

## Update the installed command

```sh
brew update
brew upgrade hegyessy/tap/zev
```

This updates the CLI used to create new apps. Existing apps keep their chosen
versions.

<details>
<summary>Using a source checkout instead of Homebrew</summary>

With Erlang/OTP 28+, rebar3 and Git installed:

```sh
git clone https://github.com/hegyessy/zev.git
zev/bin/zev new fieldnotes
cd fieldnotes
bin/zev server --port 4000
```

Without the installed `zev` command, use the app's `bin/zev` for project commands.

</details>

For installation or tool problems, run `zev doctor` inside the affected app.
See [CLI diagnostics](https://hegyessy.github.io/zev-docs/docs/cli/) for what it checks.

## Upgrade an app

Read the [0.12.0 release notes](https://hegyessy.github.io/zev-docs/docs/release-0-12-0/)
before changing dependencies. Check for removed packages and any steps
needed to preserve application data.

Stop the server and commit the current configuration and lockfile. From the
app directory, preview with `bin/zev upgrade --dry-run`. Run `bin/zev upgrade`
to update the packages together and run the tests. Review and commit
`rebar.config`, `rebar.config.script` if present, and `rebar.lock`. Restart
the server and rebuild packaged releases.

## Repository layout

- `apps/`: framework libraries, development tools, and CLI.
- `docs/site/`: the `zev_docs` documentation website and its tested guide snippets.
- `docs/contributing/`, `docs/design/`: contributor instructions and design records.
- `examples/`: one small [Hello app](examples/README.md) for checking the framework from a separate consumer.
- `scripts/`: shared verification and release tooling.

## Run the documentation app

1. Download the framework with `git clone https://github.com/hegyessy/zev.git`
   if needed, then open a terminal in its `zev/` folder (the one containing `apps/`).
2. Enter the documentation app's folder and start its server:

   ```sh
   cd docs/site
   bin/zev server
   ```

3. Open **http://127.0.0.1:8080/**. Start with **Your first app** for a guided
   tutorial. The [local guide](http://127.0.0.1:8080/docs/local-examples) shows
   how to build your own example app.
4. When finished, type `q().` in the Erlang shell to stop the server.

The documentation site's launcher uses the CLI in your checkout.
Add `--port 4000` to use a different port.

The first source build downloads the documentation site's pinned, checksum-verified
standalone Tailwind compiler from GitHub. This also happens when running
`rebar3 compile` or `rebar3 eunit` from the framework root. This compiler needs
no JavaScript runtime. The optional CSS recipe and contributor browser tests use
Deno. The compiler cache and generated CSS stay ignored by Git; see the
[Tailwind integration guide](https://hegyessy.github.io/zev-docs/docs/tailwind/).

The **Saved data** navigation section includes database setup, backups and
recovery, seed data, and a worked example of changing saved records. Start at
**http://127.0.0.1:8080/docs/state**.

<details>
<summary>Editing the documentation</summary>

See [documentation contribution steps](docs/contributing/documentation.md). Templates live in `docs/site/priv/views/docs/`, with code samples in
`docs/site/priv/docs/snippets/`. The catalog and navigation are in
`docs/site/src/zev_docs_catalog.erl`. The development server reloads saved edits.
From the repository root, run `scripts/test_docs.sh` to check the greeting,
worker, static assets, pages, components, layouts, forms, and minimal-app
tutorials in fresh generated projects using the exact code samples displayed
in the docs.

The documentation site's `.zev` selects `zev_docs` and sets `build_root=../..`. Commands build
from the shared repository root; page generation writes inside `docs/site/`.
`zev test` runs the shared repository's test suite. See
[apps in a shared repository](https://hegyessy.github.io/zev-docs/docs/development/).

</details>

### How a request travels

Open **http://127.0.0.1:8080/docs/how-it-works** in the running documentation
app for a visual, plain-language walkthrough from the browser to your page and
back. It follows a real member page, explains the shorter paths for redirects
and errors, and includes expandable notes for unfamiliar Erlang terms.

## Development reload

Run `zev server` to watch source, templates, and assets. Resource edits preserve
application state; Erlang source edits restart the application.

The [development guide](https://hegyessy.github.io/zev-docs/docs/development/) covers browser refresh, unsaved forms,
reload failure recovery, watched directories, and browser testing.

## A minimal app

To try a small text-only app, create one in your projects folder:

```sh
zev new hello_app
cd hello_app
```

Replace `src/hello_app.erl` with:

```erlang
-module(hello_app).
-behaviour(zev_app).
-export([routes/0]).

routes() ->
    [zev:get(~"/", fun(_) -> zev_http:text(~"Hello from Erlang!") end)].
```

Replace `test/hello_app_home_page_tests.erl` too, so its check matches the new answer:

```erlang
-module(hello_app_home_page_tests).
-include_lib("eunit/include/eunit.hrl").

page_test() ->
    App = zev:compile(hello_app, #{port => 0}),
    Response = zev_web:handle(App, zev_web:request(get, <<"/">>)),
    ?assertMatch(#{status := 200, body := <<"Hello from Erlang!">>}, Response).
```

Run `zev test`, then `zev server --port 4000`, and open
**http://127.0.0.1:4000/**. Stop with `q().`.

<details>
<summary>Framework startup details</summary>

`zev:start(Module)` uses the configured/default port. `routes/0` is the only
required callback. `config/0` and `children/0` are optional. The default bundle
starts its dependencies, supervises the listener, discovers Mustache templates
in `priv/views/`, and serves files from `priv/static/` under `/static/`.
No layout is applied unless configured. No app-specific application callback
or supervisor module is required.

The default directories are relative to the application's `ebin` directory,
not the shell's working directory. Missing directories are treated as empty.
Compiled standalone modules use a sibling `priv` directory. Build metadata and
dependencies are ordinary rebar3/OTP files, also used by the CLI scaffold.

</details>

## Configuration and lifecycle

Declare differences from defaults in `config/0` and application workers in
`children/0`. Use `zev:start/1,2`, embed `zev:child_spec/1,2`, or use the shared
`zev_application` OTP callback.

The [configuration guide](https://hegyessy.github.io/zev-docs/docs/configuration/) documents precedence, all options,
static assets, application ownership, and socket-free compilation.

### Server environment settings

Use the optional `zev_env` library for explicit startup settings and secret files.
Follow [server environment settings](https://hegyessy.github.io/zev-docs/docs/configuration/)
for installation, typed helpers, and optional `.env` files.

## Saved data

For your own generated app, start with [Data stores](https://hegyessy.github.io/zev-docs/docs/state/)
and [sessions for forms](https://hegyessy.github.io/zev-docs/docs/sessions/). Neither requires a framework clone.
Continue with [Records](https://hegyessy.github.io/zev-docs/docs/records/)
and [Models](https://hegyessy.github.io/zev-docs/docs/models/) for reading, saving and validating records,
competing saves, relationships, search, and pagination.

To keep signed-in users’ records in SQL, follow
[Private todos in PostgreSQL](https://hegyessy.github.io/zev-docs/docs/postgresql-app/): separate
users, verified connections, migrations, and a packaged app using the same saved records.
For a project URL and API key instead of a database connection, follow
[Supabase saved data and login](https://hegyessy.github.io/zev-docs/docs/supabase/). The
walkthrough adds Supabase Auth or keeps local account verification explicitly.

Use the [release control guide](https://hegyessy.github.io/zev-docs/docs/releases/) to identify and stop a
packaged release with its stable localhost identity and ordinary control commands.

The [documentation site](https://hegyessy.github.io/zev-docs/docs/local-examples/) links to
tested guides for building your own app, including the saved-data guide above.

## Page contract

Pages use method callbacks such as `get/1` and `post/1`, plus `render/1`. They return
`{render, Data}`, `{render, Data, Options}`, or an ordinary HTTP response.
See [the page contract](https://hegyessy.github.io/zev-docs/docs/views/).

## Request error diagnostics

Request failures return a generic 500 with an error identifier. Server logs
include sanitized stages and source locations. See
[request diagnostics](https://hegyessy.github.io/zev-docs/docs/development/).

## Request summaries and startup URL

The default bundle logs request summaries and announces the listener URL.
See [logging options and examples](https://hegyessy.github.io/zev-docs/docs/configuration/).

## Query strings

Use `zev_http:query/1,2` or the independent `zev_query:parse/1,2` parser.
See [query parsing, duplicate policy, and limits](https://hegyessy.github.io/zev-docs/docs/routing/).

## Context

Request fields, path `params`, middleware `state`, and handler `data` have distinct
roles. See [the context shape and middleware rules](https://hegyessy.github.io/zev-docs/docs/routing/).

## Renderers and layouts

Pages select registered renderers and an optional layout. Tagged content keeps
rendered fragments distinct from ordinary text. See
[Layouts](https://hegyessy.github.io/zev-docs/docs/layouts/), [Components](https://hegyessy.github.io/zev-docs/docs/components/) and
[Adapters](https://hegyessy.github.io/zev-docs/docs/adapters/).

## Mustache adapter

The optional adapter discovers and parses templates at startup or explicit
resource refresh. See [Templates](https://hegyessy.github.io/zev-docs/docs/templates/).

## Package boundaries

| Application | Responsibility | Dependencies beyond OTP |
| --- | --- | --- |
| zev | Default configuration, supervised startup, and assembly | Files, HTTP, web, view, Mustache |
| zev_files | Startup file discovery | None |
| zev_router | Pure method/path matching to arbitrary values | None |
| zev_live | Server-rendered components with independent state and one shared browser stream | Web, sessions, CSRF, cowlib |
| zev_html | Build, validate and render HTML trees in Erlang | None |
| zev_asset_manifest | Verify built files and look up fingerprinted asset URLs | None |
| zev_static | Optional static HTML/asset export and validation | Router |
| zev_http | HTTP helpers, queries/forms, origin checks, context, middleware, diagnostics | None |
| zev_env | Explicit environment settings and secret-file reads | OTP only |
| zev_session | Optional server-side sessions and bounded memory store | HTTP, OTP crypto |
| zev_session_mnesia | Optional durable session adapter | Session; OTP Mnesia |
| zev_session_redis | [Shared sessions on Redis or Valkey](docs/site/priv/views/docs/sessions.md) (source preview) | Session, eredis, OTP SSL |
| zev_csrf | Session-bound protection for forms and JSON requests | Session, HTTP |
| zev_cors | Explicit browser cross-origin permissions | HTTP |
| zev_webauthn | Experimental passkey (WebAuthn) checks and a simulated test device | OTP crypto only |
| zev_passkey | Experimental passkey sign-in: session challenge, `<pass-key>` browser element | WebAuthn, session, HTML |
| zev_store | Models, queries, transactions and supervised connections | OTP crypto |
| zev_libsql | [Record storage on a libSQL server](docs/site/priv/views/docs/adapters.md#libsql) (source preview) | Store, OTP SSL and public_key |
| zev_sqlite | Native SQLite tables | Store, esqlite (needs a C compiler) |
| zev_postgres | PostgreSQL tables | Store, epgsql, OTP SSL |
| zev_surrealdb | Optional [revision-checked JSON documents](docs/site/priv/views/docs/adapters.md) in SurrealDB 4 (source preview) | OTP public_key, SSL, crypto |
| zev_supabase | Optional HTTP Data API, Auth and server token handles | OTP public_key, SSL, crypto |
| zev_firestore | Optional [revision-checked Firestore documents](docs/site/priv/views/docs/adapters.md) (source preview) | OTP public_key, SSL, crypto |
| zev_supabase_web | Optional sign-in, protected routes and scoped Supabase contexts | Supabase, HTTP, session, env |
| zev_web | Route composition, ordinary form feedback and Cowboy transport | Router, HTTP, Cowboy |
| zev_view | Page methods, renderers, layout boundary | HTTP |
| zev_mustache | Mustache adapter | Files, view, bbmustache |
| zev_frontmatter | Optional YAML front matter | yamerl |
| zev_content | Optional published content and read-only article queries | Files, view, HTTP, router |
| zev_markdown | Optional static Markdown adapter | Files, view, MÖRK |
| zev_tailwind | Optional standalone CSS compilation and verified tool cache | No framework dependencies; build only |
| zev_dev | Opt-in resource refresh, code restart, and browser reload | Bundle, files, HTTP; development only |
| zev_cli | Project, page, route, template, model, and resource generation; rebar3 shortcuts | None; development only |

An adapter is a module that lets Ze'ev use a particular tool to render pages or store data;
see [how adapters are chosen and swapped](https://hegyessy.github.io/zev-docs/docs/adapters/).

The [documentation website](docs/site/README.md) and [example applications](examples/README.md)
live outside `apps/`; they are consumers of these libraries.

### Install one library

For an existing Erlang project, install just the router as follows.
You need the [tools](#scaffold-an-application) listed above.

1. Add `zev_router` to the `deps` list in `rebar.config`. Keep any existing libraries:

   ```erlang
   {deps, [
       {zev_router, "~> 0.12.0"}
   ]}.
   ```

   Also copy the `{hex, ...}` entry from the `rebar.config` of an app made
   with `zev new`. It holds the package registry's address and public key.

2. Open `src/your_app.app.src` (using your app's name). Add `zev_router` to
   the `applications` list, keeping its other entries. For example:

   ```erlang
   {applications, [kernel, stdlib, zev_router]},
   ```

3. Run `rebar3 compile` from your project folder. It downloads and builds the router.
4. Commit both edited files and the generated `rebar.lock` to Git.
   Add `_build/` to `.gitignore` if it is not already there.

<details>
<summary>What does this configuration mean?</summary>

The requirement accepts compatible fixes to that release. rebar3 downloads
packages from the registry in the `hex` entry and checks their signatures.
`rebar.config` controls downloading; the `applications` list tells Erlang which libraries your app needs to run.
The router needs no web server or template library.

</details>

<details>
<summary>Optional: test a library from a framework checkout</summary>

Router and HTTP build and test alone:

```sh
cd apps/zev_router
rebar3 eunit
```

</details>

## Sessions and browser APIs

Ze’ev includes optional `zev_session`, `zev_csrf`, and `zev_cors`
packages for HTML forms and browser APIs. Follow the
[Forms](https://hegyessy.github.io/zev-docs/docs/forms/) installation steps
to add them to an app created with `zev new`.

Follow the [sessions guide](https://hegyessy.github.io/zev-docs/docs/sessions/) for setup, the session helpers, JSON requests
and frontends on another origin. Use the [HTTPS deployment guide](https://hegyessy.github.io/zev-docs/docs/https-deployment/)
when putting the app behind a public proxy. For contributors, the [security design](docs/design/session-security.md)
records guarantees, tests, and remaining work. The documentation site serves
guides and a health endpoint.

## Optional data libraries

Generate a working resource in an app with `bin/zev generate resource book title:text --path /books`.
Stop the server, preview the tables with `bin/zev db status --offline` and
apply the plan with `bin/zev db setup --offline`. Follow the
[Fieldnotes tutorial](https://hegyessy.github.io/zev-docs/docs/fieldnotes-records/) to
edit records and handle competing changes.

Use [models](https://hegyessy.github.io/zev-docs/docs/models/) and
[queries](https://hegyessy.github.io/zev-docs/docs/records/) in ordinary Erlang code.
The store works independently of the web framework. Choose
[SQLite](https://hegyessy.github.io/zev-docs/docs/state/) for a local file or
[PostgreSQL](https://hegyessy.github.io/zev-docs/docs/postgresql/) for a shared database.
See [database operations](https://hegyessy.github.io/zev-docs/docs/database-operations/)
for backups and schema changes.

## Boundaries and defaults

- Static segments beat parameters. Choose the most specific complete path
  before its method; a method mismatch never falls through to a less specific
  route. Duplicate method/pattern shapes fail compilation.
- `zev routes` lists explicit methods and paths, including static
  files, without starting application workers or a listener. See the
  [matching rules and limits](https://hegyessy.github.io/zev-docs/docs/routing/).
- HEAD uses its explicit route or falls back to GET. Page callbacks follow the
  matched route method; an unregistered head/1 cannot override GET fallback.
  Cowboy suppresses the body on the wire. OPTIONS/Allow are supplied for known
  paths; this does not implicitly enable CORS.
- Trailing/repeated slashes are significant. Paths are limited to 8 KiB and
  128 segments. Parameters decode once; malformed escapes, control bytes,
  decoded slashes/backslashes, and dot segments are rejected. Do not decode again.
- Transport defaults: HTTP/1.1, loopback, 1 MiB accepted body limit, absolute
  five-second body-read deadline, bounded headers. Bodies buffer before
  middleware. Chunk sizes are hints, not hard VM memory ceilings. Options:
  port, ip, max_body_bytes, body_timeout_ms, max_connections.
- URL-encoded forms have a 64 KiB / 128-field limit. Malformed encoding and
  duplicate fields are rejected. Multipart forms are not implemented.
- Headers are validated; framing belongs to Cowboy. Use `zev_http:cookie/4`
  instead of raw Set-Cookie headers. Cookie options: path, max_age, http_only,
  secure, same_site. A response holds one cookie per name.
- The generated app examples use the public session and CSRF libraries. Their
  explicit development HTTP setting permits cookies without Secure on loopback;
  see the sessions guide for HTTPS configuration.
- Request failures become generic 500s with an error identifier; server-side
  diagnostics explain common mistakes and include sanitized source information.
  Framework responses receive nosniff. Cowboy parser errors bypass application
  middleware. All loaded application code is trusted.

Ze’ev includes experimental streaming and an optional
[durable session adapter](https://hegyessy.github.io/zev-docs/docs/durable-sessions/). TLS setup,
authentication providers, a general authorization package, handler execution
deadlines, and rate limiting remain application responsibilities.
Readability, modularity, and developer experience are the current priorities.
There are no comparative performance or production-security claims.

## Run the tests

Ze'ev is tested locally during early development. Pull requests and pushes do
not need hosted CI. Run the checks relevant to your change before merging and
record their results in the PR. Use OTP 28 to verify the minimum supported runtime.

For a generated app, run `zev test` from its folder. The following checks are
for framework contributors working in a cloned repository.

From the repository root, run `rebar3 eunit`. This includes framework libraries,
the documentation site, and the small Hello verification app against the current
checkout. The guide checks assemble disposable apps from the displayed code;
`escript scripts/test_distribution --integration` exercises independent packages
and a fresh generated app.

Run `escript scripts/test_generators` to exercise the installed and project
CLI generators in a temporary app, including their emitted tests, setup guide,
model revision checks, and session/CSRF-protected resource forms.

Run `escript scripts/test_durable_sessions` for the durable session
adapter's external installation, expiry, renewal, and revocation across clean
shutdowns and crashes. Add `--browsers chromium,webkit` for real browser checks.

## Verify distribution

Run `escript scripts/test_distribution --integration` to verify independent
packages, generated applications, CLI releases, documentation snippets, reload,
and coordinated upgrades using a temporary local package registry.

The maintainer [release procedure](docs/contributing/releasing.md) covers metadata checks, coordinated version
updates, optional-library and installed-CLI tests, and verification against published packages.

Dependencies and checksums are pinned in `rebar.lock`.

## License

Ze'ev is open source under the [BSD 3-Clause license](LICENSE).
Code that Ze'ev generates in your app is yours to use under any terms.
