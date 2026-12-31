Release 0.1.0-alpha.9.

Alpha.9 makes the path from a new application to a useful, maintainable feature
much more direct. It also strengthens the development loop, documentation, and
release tooling without adding runtime dependencies to ordinary applications.

## Highlights {#highlights}

- Build a private, searchable resource from one task-oriented guide. The
  resource generator can now add search, meaningful list labels, boolean
  controls, revision-protected deletion, database maintenance wiring, and an
  isolated test store while leaving authentication and authorization policy in
  the application.
- Get clearer feedback during development. Route inventory, consistent option
  errors, safer reload behavior, explicit database commands, and more honest
  project-local dry runs make failures easier to understand and recover from.
- Compose and publish applications with fewer bespoke helpers. Alpha.9 adds
  shared path construction, static export, an adapter guide, improved static
  asset caching/compression, and documented Tailwind and Deno/esbuild paths.
- Maintain the framework with a smaller toolchain. The supported test and
  release workflows now use Erlang and Deno; they no longer require separate
  Python or Node.js installations.

## Compatibility {#compatibility}

- Upgrade every Ze'ev dependency together and regenerate the application
  lockfile. Updating Homebrew changes only the global CLI, not an existing
  application's dependency pins.
- Code that matches configuration failures must adopt the new
  `{invalid_option, Scope, Key, Reason}` tuples described below.
- Static responses now use content-derived ETags, encoding negotiation, and
  conditional-request status codes. Set `static.compress` to `false` if an
  application must opt out of prepared gzip responses.

## Detailed changes {#changes}

- Extend generated resources with opt-in text search, display fields, and
  revision-protected browser deletion. Generate boolean selects, first-resource
  database maintenance wiring, and an isolated Mnesia test helper. Add a
  task-oriented private-resource guide covering login, logout, ownership,
  authorization, testing, and deployment, and clarify project-local CLI
  bootstrap side effects for dry runs.

- Keep private inputs for manual asset processors outside the development
  watcher's restart path. Only published files refresh the app; saving an input
  or a failed CSS build preserves the running app and browser reload connection.
  Tailwind continues to watch its inputs when configured.

- Run the asset, Tailwind, Markdown, content, user-guide, durable-session,
  live-directory, reload, documentation, and stream lifecycle tests with Deno from
  `tools/browser`, whose `deno.lock` pins Playwright 1.63.0 and `@std/assert`.
  Install them with `deno install --frozen` and `deno task browsers` in that
  directory. The Erlang harness passes inputs as environment variables and
  explicit permissions, an unknown or empty browser selection fails instead of
  running no tests, and a standard-input lifeline lets Playwright close its
  browsers if the harness goes away. Release checks also type-check, lint, and
  format-check the tests, run the non-browser tests, and run a browser smoke
  check with retained logs on tooling changes. The Tailwind check counts
  compiler runs from plain text, so coloured CI output no longer hides them.
  Reload browser checks now use `ZEV_TEST_BROWSERS` instead of a script path in
  `ZEV_BROWSER_CHECK`. Manual sessions/HTTPS suites and the asset-fingerprint
  investigation also run with Deno: the suites share a captured Erlang fixture,
  HTTPS retains its exact-wire proxy through Deno's Node compatibility layer,
  and the fingerprint prototype uses `Deno.serve`, Web Crypto, and pinned esbuild
  0.28.2. The CSS recipe browser check also uses Deno; release CI installs no
  Node/npm tooling or separate Playwright module. All maintained browser and
  asset checks run without a separate Node.js installation.

- Add an adapters overview to the documentation site. It explains how Ze'ev
  uses adapter modules for rendering, sessions, and records; how an app chooses
  or swaps one; what a swap still requires; and where to start writing your own.

- Replace the release coordinator and recovery tests with
  `escript scripts/release` and `escript scripts/test_release_automation`.
  Preserve reviewed-head validation, immutable tags, interrupted publication,
  and tested Homebrew and standalone-example retries. Release workflows install
  Erlang tooling before coordination; no maintained tooling requires Python.

- Replace the asset-serving, optional CSS processing, and Tailwind Python
  drivers with `escript scripts/test_assets`, `escript scripts/test_asset_processing`,
  and `escript scripts/test_tailwind`. Preserve browser refresh, compressed wire
  bytes and cache validators, canonical CSS builds and failure retention,
  Tailwind source scanning, coherent code/CSS recovery and clean relocated
  releases. Full distribution integration now needs neither Python nor Node.js.
  Browser assertions and the CSS recipe use Deno.

- Replace the reload and SSE Python drivers and local live-directory helper
  with `escript scripts/test_reload`, `escript scripts/test_sse`, and
  `escript scripts/live_directory`. Preserve real CLI reloads, failure isolation
  and recovery, opt-out modes, live cards, offline recovery and revision conflicts,
  and browser protection of dirty forms and POST pages across runtime restarts.
  Erlang owns shells and browser processes; browser restart requests are atomic.
  Local prototype preparation uses only OTP and preserves example release pins.

- Replace the generated-app user-guide, Markdown, and content Python drivers
  with `escript scripts/test_user_guides`, `escript scripts/test_markdown`, and
  `escript scripts/test_content`. Preserve displayed configuration and setup
  expressions, session/CSRF forms and records, browser reload and safe rendering,
  bundle images and bodyless HEAD responses, and relocated releases with hidden
  sources. Erlang prepares canonical snippets and owns application processes;
  Playwright assertions use Deno.

- Replace the durable-session Python demo helper and test driver with
  `escript scripts/durable_sessions` and `escript scripts/test_durable_sessions`.
  Preserve the canonical standalone application, both hostname cookie jars,
  validation and CSRF checks, saved names and revocation across shutdowns and
  crashes, and offline expiry and store lifecycle checks. The local demo helper
  uses OTP-only process launching; browser assertions remain in Playwright,
  with Erlang owning the application VMs and each crash/restart.

- Replace the data, database-maintenance, and schema-recovery Python drivers with
  `escript scripts/test_data`, `escript scripts/test_database_maintenance`, and
  `escript scripts/test_database_schema`. Preserve real form edits, cursor and
  write persistence across restarts/crashes, offline generated-app and release
  commands, backups and identity/overwrite refusals, and interrupted schema
  change recovery. Executable schema fixtures remain checked against canonical
  guide snippets. Private helpers parse pagination links and submit URL-encoded
  forms, and synchronize direct-response cookies before the next request;
  consumers gain no dependencies.

- Replace the five embedded Python preparation blocks in `scripts/test_docs.sh`
  with Erlang functions in the private tooling project. Continue executing the
  displayed shell commands and canonical worker, asset, component, form, and
  minimal-app snippets. Validate SVG with OTP's XML parser and reject missing
  or ambiguous edit anchors. No Python is needed for this shell tutorial check.

- Replace the generator and path-helper drivers with
  `escript scripts/test_generators` and `escript scripts/test_path_helpers`.
  Preserve separately packaged CLI generation, emitted setup guides and tests,
  model contracts, typed/escaped/CSRF-protected forms and competing saves, OTP-only
  router checks, and standalone example HTTP links and redirects. Shared private
  helpers read actual form fields and execute setup expressions in real shells;
  framework consumers retain their dependencies.

- Replace the standalone directory driver with `escript scripts/test_directory`
  and retire its Python release-control helper. Preserve real form submissions,
  template/code reloads, graceful restarts, abrupt VM crashes, and packaged
  release persistence with launcher identity and stop checks. Private integration
  tooling uses pinned HTMerl to read form fields; framework consumers gain no
  dependencies. Release scenarios clear inherited node/config overrides before
  adding their intentional settings.

- Replace the optional-install and database onboarding drivers with
  `escript scripts/test_optional_install`, preserving the exact displayed
  dependency and database snippets, dependency closures, shared Git pins,
  unchanged lockfiles, and `--github` and `--command PATH`. Release checks still
  build an actual OTP release and drive its launcher's `rpc`, `eval`, and `stop`
  commands, verifying node name and OS process ID before writes or stops. They
  now read the displayed release configuration snippets, and editing a generated
  file fails when its expected anchor is missing. Integration helpers supply
  `SHELL=/bin/sh` to erlexec's port program when `SHELL` is unset or empty, so
  these checks also run in noninteractive environments.

- Replace standalone distribution checks with
  `escript scripts/test_distribution`, preserving package closures, shared Git
  pins, fresh-clone lockfiles, generated consumers, and coordinated upgrades.
  `--packages` and `--github` remain available. All modes use Erlang/OTP and
  external build tools; browser assertions retain their current runtime.

- Replace installed-CLI checks with `escript scripts/test_installed_cli`,
  preserving generated consumers, route inventories, project delegation, and
  `--command PATH` for Homebrew validation. Local Git fixtures and URL rewriting
  now use Erlang.

- Replace the docs CLI driver and generated fake Python executable with
  `escript scripts/test_docs_cli` and an Erlang fixture. Private tooling gains
  process, HTTP, and disposable-file helpers with ownership and group cleanup;
  pinned `erlexec` needs `make` and a C++17 compiler. Use `--unit` for helper
  tests; Common Test scenario logs live under `tools/integration/_build/test/logs/`.
  Framework consumers gain no dependencies.

- Replace release pin checks and updates with `escript scripts/release_metadata`
  and EUnit tests in the private tooling project. It requires OTP 28+ and
  rebar3, preserves dry-run checks and historical exclusions, and adds
  `--root DIRECTORY` and `--json` for callers.

- Remove the one-off asset benchmark driver and fixture.

- Add optional, independently usable `zev_static` for exporting explicit pages
  and assets through an ordinary rendering function. It depends only on the
  router and OTP. Export the documentation catalog with
  `escript docs/site/bin/static export`. Support root and project-prefix GitHub Pages
  sites, nested directory indexes, generated-link checks, and a publishing
  walkthrough. Static example links lead to local setup instructions; the local
  documentation application keeps its read-only teaching handlers.

- Replace the contributor documentation checker with
  `escript scripts/check_docs`, using OTP and the pinned HTMerl parser in a
  private tooling project. It requires OTP 28+ and rebar3; framework consumers
  gain no dependencies. Use `--test` for checker tests or `--root DIRECTORY`
  to validate another checkout.

- Add `zev_router:path/2,3` for encoded links and redirects from shared route
  patterns, and `zev_router:prefix/2` for literal hosting prefixes in declarations.
  Accept decoded binary parameter values, enforce the existing path limits, and
  report invalid values or missing/extra keys. Replace the application-owned
  prototype with these OTP-only helpers; demonstrate shared profile addresses and
  page/asset prefixes for the GitHub Pages documentation-export scenario. Helpers
  construct paths; applications still reserve IDs such as `new` where a literal
  route would win. Static export and named-route verification remain separate.

- Add `zev routes` to list explicit methods and paths, including configured
  static files, without starting application workers or a listener. Add
  `zev:routes/1,2`, `zev_web:routes/1` for declarations, and
  `zev_router:routes/1` for compiled routers. Inventories sort by path then method
  and preserve declared parameter names; inferred HEAD/OPTIONS support is
  explained separately. Document the existing routing and decoding contract.

- Standardize configuration, view, content-loader, and request-log option errors
  as `{invalid_option, Scope, Key, Reason}` without supplied values. Unknown keys
  now use `{invalid_option, Scope, options, {unknown_keys, SortedKeys}}` for all
  `zev_options:allowed/3` consumers, including CORS, sessions, CSRF, and SSE.
  This replaces previous `invalid_config`, `unknown_options`,
  `unknown_view_options`, `unknown_content_options`, `invalid_content_prefix`,
  `invalid_content_asset_limit`, `invalid_layout`, and request-log error forms;
  update callers that catch those tuples. Reject malformed renderer registrations
  with the same convention and retain sanitized diagnostic hints. Add
  `zev_cowboy:addr/1` for actual listener bindings and executable configuration
  examples for restoring defaults and replacing renderer aliases.

- Add optional standalone Tailwind CSS setup with `zev new --tailwind` and
  `zev add tailwind`, pinned/checksummed tools, Git-ignored generated CSS, and
  build/release hooks. Development reload publishes templates and CSS together
  after successful compilation. Migrate the documentation layout to Tailwind
  and add an Integrations documentation section with Tailwind as its first page.

- Document an optional Deno/esbuild CSS recipe with atomic output replacement,
  development reload, and a production build hook that fails before packaging
  incomplete assets. The app owns `deno.json`, pinned esbuild 0.28.2, and the
  `deno.lock` created by its first `deno task assets`. Production runs
  `deno task --frozen assets`; failed downloads, lock drift, compiler errors or
  warnings, and empty output preserve the previous CSS and packaged release.
  Plain applications still need no JavaScript toolchain.

- Revalidate static files with content-derived ETags and prepare beneficial gzip
  copies at load time, with correct encoding negotiation and conditional GET/HEAD.
  Originals reserve the existing asset-body budget first; optional gzip uses only
  spare capacity. Set `static.compress` to `false` to disable compression. Add MIME
  types for `.mjs`, `.woff`, `.ttf`, `.otf`, and `.avif`. This changes default asset
  response headers and adds 304/412/400/406 handling for conditional/encoding requests.

- Automate coordinated releases through a reviewed release PR, published-tag
  installation checks, and tested Homebrew and standalone-example updates.
  Interrupted releases can resume without moving tags or duplicating PRs.

## Upgrade {#upgrade}

Use `v0.1.0-alpha.9` for all Ze’ev dependencies, including optional libraries. Run `rebar3 upgrade` with the packages declared in your app, then `bin/zev test`. Commit both configuration and regenerated lockfile. Rebuild packaged releases. Updating Homebrew only upgrades the global CLI.

Review the compatibility notes above and the [upgrade guide](https://github.com/hegyessy/zev/blob/main/README.md#upgrade-an-app).
