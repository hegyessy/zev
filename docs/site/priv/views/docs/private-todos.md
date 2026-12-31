Build `tasknotes`: Alice and Bob sign in with local usernames and passwords, then create, search, edit, and delete their own todos. Accounts and todos survive a restart; browser sessions stay in memory, so restarting signs everyone out. Your app owns account verification and access rules; Ze'ev supplies sessions, browser protection, and record storage.

## Before you start {#prerequisites}

Complete [Your first app](/docs/getting-started) and use OTP 28 or newer. Building the SQLite adapter requires a C compiler. Keep the CLI and every Ze'ev dependency on the same version, including the generated app's existing dependencies.

Start with a new app and an empty database. The example makes usernames permanent account identifiers: lowercase ASCII names such as `alice` and `bob`. It has operator-created accounts, with no public registration, password recovery, account deletion, or username changes. Follow the steps locally before configuring [HTTPS](/docs/https-deployment) for hosting.

## Generate the resource {#generate}

Run these commands from your projects folder. The preview prints the files it would create; the second generator command writes them:

@snippet private_resource_generate "Terminal · your projects folder, then tasknotes/" terminal

All remaining paths and commands are relative to `tasknotes/`. Read `docs/generated/todo.md` for the generated files. Skip its database commands for now. The generated resource is public. Add sign-in and ownership checks before serving it, then install the database in [account setup](#accounts). Leave `ZEV_DATABASE` unset so development and release each use their own SQLite file.

## Install storage and password verification {#setup}

Resource generation adds sessions, CSRF, the model store and SQLite. Check that each package below appears once in your dependencies.

Keep all Ze’ev packages on the same version. Password verification uses the maintained OTP `crypto` application: PBKDF2-HMAC-SHA-256 with 600,000 iterations, a random 16-byte salt, and a 32-byte result. The database stores the encoded result and its parameters, never the original password.

@snippet private_resource_dependencies "rebar.config · generated storage and session dependencies"

Replace the list inside the `applications` entry in `src/tasknotes.app.src`, retaining its generated name, version, and other metadata:

@snippet private_resource_applications "src/tasknotes.app.src · applications entry"

<details class="explainer"><summary>Create the password and account modules</summary>
<div class="code-block"><div class="code-label">src/tasknotes_password.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_password}}</code></pre></div>
<div class="code-block"><div class="code-label">src/tasknotes_accounts.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_accounts}}</code></pre></div>
</details>

Replace the generated model and database module before installing the store. `owner_id` belongs to server code; it is never an editable form field. Both accounts and todos share the application-owned database.

<details class="explainer"><summary>Replace the model and database module</summary>
<div class="code-block"><div class="code-label">src/tasknotes_todo.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_model}}</code></pre></div>
<div class="code-block"><div class="code-label">src/tasknotes_db.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_db}}</code></pre></div>
</details>

## Add login and logout {#authenticate}

Create these files. The login handler looks up the account, returns the database connection to the pool, then verifies the password. Other requests can use the connection during that calculation. Only a verified account ID reaches `zev_session:renew/2`; incorrect usernames and passwords produce the same message.

<details class="explainer"><summary>Create authentication, login, and logout files</summary>
<div class="code-block"><div class="code-label">src/tasknotes_auth.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_auth}}</code></pre></div>
<div class="code-block"><div class="code-label">src/tasknotes_login_page.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_login}}</code></pre></div>
<div class="code-block"><div class="code-label">priv/views/login.mustache · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_login_template}}</code></pre></div>
<div class="code-block"><div class="code-label">src/tasknotes_logout.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_logout}}</code></pre></div>
</details>

A successful login replaces session data and rotates the session identifier and [CSRF token](/docs/glossary#csrf), which protects browser form submissions. Logout clears the session. Add its form near the heading in the generated todo list:

@snippet private_resource_logout_form "priv/views/todo/index.mustache · add near heading"

Replace `src/tasknotes.erl` with this complete module. The home page stays public at `/`. Private routes run browser protection, sign-in checks, then store assignment; unauthorized visitors are redirected before private data is loaded. `APP_ORIGIN` defaults to `http://127.0.0.1:8080`. Use that exact address in your browser.

`zev_web:group/2` adds browser protection and sign-in checks to each declared route. The route-local `Store` list runs afterward only for todo routes; logout needs no database. Each todo route names its action explicitly, such as `zev_view:page(tasknotes_todo_page, show)`. The login page keeps its `get/1` and `post/1` method callbacks, and logout remains an ordinary function handler.

<details class="explainer"><summary>Replace the application module</summary>
<div class="code-block"><div class="code-label">src/tasknotes.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_app}}</code></pre></div>
</details>

## Enforce ownership {#authorize}

Replace the generated page below. Collection queries include the signed-in account ID. Creation selects permitted form fields and supplies ownership on the server. Every detail, edit, update, and delete request loads the record and checks that its owner matches the session.

In `with_row/2`, each [`?=` in the `maybe` block](/docs/erlang-basics#maybe) must match before the page calls `Fun(Row)`. A missing record and another account’s record both return 404.

<details class="explainer"><summary>Replace the todo page with the authorized version</summary>
<div class="code-block"><div class="code-label">src/tasknotes_todo_page.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_ownership}}</code></pre></div>
</details>

The ownership check also covers direct requests to update and delete URLs. Revision checks prevent overwriting a competing edit. To apply one ownership rule across several models, see [scoped stores](/docs/records#scope).

`zev_model_form:bind/3` keeps the submitted title and completion state for validation and conflict responses. On creation the server supplies the signed-in username. When editing, the model refuses owner changes.

### Add a second resource to grouped routes {#second-resource}

This step is optional. For just the private todos, skip to [account setup](#accounts). To add a shared book catalog to `tasknotes/`, preview and generate the resource with manual registration. All signed-in users can access these books. The todo page still enforces ownership.

@snippet resource_second_generate "Terminal · tasknotes/" terminal

`--manual-database` preserves `tasknotes_db`. In `src/tasknotes_db.erl`,
append this module name to the list returned by `models/0`. Separate it
from the previous entry with a comma.

@snippet resource_second_schema "src/tasknotes_db.erl · additional model"

`--no-route` leaves the custom route groups intact. In `src/tasknotes.erl`,
put a comma after the last todo route and insert these declarations before
the group's closing `])`. Reuse its `Store` variable. Keep the public home
and login routes outside.

@snippet resource_second_routes "src/tasknotes.erl · additional protected routes"

Run `bin/zev routes` to see all six `/books` declarations. The [account setup](#accounts) below creates the book table along with the accounts and todos. Once the tests pass and the server is running, sign in as Alice and add a book at `/books`. Bob should see it too.

## Create Alice and Bob before serving {#accounts}

Create the development configuration, then update `rebar.config` so the development shell and packaged release both load it. Replace the generated `shell` and `relx` entries with the complete entries below; keep the other settings. Add `data/` to `.gitignore`.

@snippet private_resource_config "config/sys.config · complete file"

@snippet private_resource_rebar "rebar.config · shell and relx configuration"

With the server stopped, run `bin/zev build`. Open an operator shell with the development configuration. It loads the application code without starting the HTTP server:

@snippet private_resource_operator_shell "Terminal · tasknotes/" terminal

At the Erlang prompt, install the fresh database and create Alice and Bob. End the expression with its period:

@snippet private_resource_setup "Erlang shell · tasknotes/" terminal

Use a UTF-8 terminal. Choose different passwords of at least 15 characters and at most 1,024 UTF-8 bytes. Enter them only at the hidden prompts. Expect a prompt for each username, then `{ok,<<"bob">>}`. Exit with `q().` before serving.

If you see `{error,unicode_terminal_required}`, set a UTF-8 locale and reopen the operator shell. If a password is rejected, run `tasknotes_accounts:create_prompt(~"alice").` or `tasknotes_accounts:create_prompt(~"bob").` for each missing account. An existing username returns a conflict and keeps its password. This example has no password recovery.

## Test and try both accounts {#test}

Remove `test/tasknotes_todo_tests.erl` and `test/tasknotes_todo_page_tests.erl`, which assume a public resource without ownership. Keep `test/tasknotes_home_page_tests.erl`.

Create this helper for the authentication tests. Each test gets a fresh in-memory SQLite database. Closing the connection discards all of its records.

@snippet private_resource_test_db "test/tasknotes_test_db.erl"

Add these three test modules. They leave your development data untouched.

<details class="explainer"><summary>Install the application and authentication tests</summary>
<div class="code-block"><div class="code-label">test/tasknotes_auth_tests.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_tests}}</code></pre></div>
<div class="code-block"><div class="code-label">test/tasknotes_accounts_tests.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_accounts_tests}}</code></pre></div>
<div class="code-block"><div class="code-label">test/tasknotes_logout_tests.erl · complete file</div><pre tabindex="0"><code>{{data.snippets.private_resource_logout_tests}}</code></pre></div>
</details>

Run `bin/zev test`; expect all tests to pass. Then run `bin/zev server`. Open `http://127.0.0.1:8080/` to see the public home page, then visit `/todos` to reach the login form. Incorrect credentials must leave you signed out.

<ol>
<li>Sign in as Alice. Create a todo, search for it, edit its title and completed state, and reload to see the saved values. Copy its detail URL. Create and delete a second todo.</li>
<li>Use a separate browser profile or private window to sign in as Bob. His list is empty. Open Alice's copied URL: expect 404. Create Bob's own todo.</li>
<li>Log Alice out. Visiting <code>/todos</code> asks her to sign in again; Bob's browser remains signed in.</li>
<li>Stop the development server with <code>q().</code>, then run <code>bin/zev server</code> again. Both browsers must sign in again. Each account's saved todos remain visible only to that account.</li>
</ol>

The supplied tests cover anonymous redirects, account verification, ownership, stale revisions, and the logout response. Add browser-level checks for invalid CSRF, login rotation, and retired cookies and tokens. Always fetch a fresh page and token after login or logout.

## Try a fresh packaged release {#deploy}

Stop the development server with `q().`. From `tasknotes/`, package the app and open its setup shell. The following commands write `config/release.config` and select a separate database in `data/release/`. Use a fresh directory for this exercise. Development data stays in place.

@snippet private_resource_release "Terminal · tasknotes/" terminal

The `console_clean` command opens an operator shell from the packaged release without starting the HTTP server. Its working directory is the packaged release. At its Erlang prompt, add the packaged libraries to the code path and start the storage libraries (including crypto), then install the new release store and create the two accounts:

@snippet private_resource_release_bootstrap "Packaged Erlang shell · load packaged libraries" terminal

@snippet private_resource_setup "Packaged Erlang shell · tasknotes/" terminal

Choose distinct passwords of at least 15 characters at the hidden prompts. Exit with `q().`, then start the release in the same terminal so it uses the exported configuration:

@snippet private_resource_release_serve "Terminal · tasknotes/" terminal

Repeat the two-browser journey against the release. To stop the foreground release, open a second terminal in `tasknotes/`, run `export RELX_CONFIG_PATH="$PWD/config/release.config"`, then `_build/prod/rel/tasknotes/bin/tasknotes stop`. Restart with the foreground command in the original terminal, where `RELX_CONFIG_PATH` is still exported. Sign in again and check that its own saved todos remain. Keep the same database configuration and node identity for setup, account creation, startup, and control; see [release control](/docs/releases#start-identify-and-stop).

## Keep local accounts signed in {#durable}

Stop the running release or development server before changing the app. To keep Alice signed in after a restart, use `zev_session_mnesia`. This stores sessions in Mnesia. Accounts and todos remain in SQLite. The browser must keep its cookie.

In `tasknotes/rebar.config`, add this entry to `deps` at the same version as the other Ze'ev dependencies, then add `zev_session_mnesia` to the `applications` list in `src/tasknotes.app.src`:

@snippet private_resource_durable_dependency "rebar.config · additional deps entry"

In `src/tasknotes.erl`, replace `store => memory,` in `config/0` and replace the existing `children/0` function. Keep both the SQLite pool and the session worker under supervision.

@snippet private_resource_durable_store "src/tasknotes.erl · sessions store entry"

@snippet private_resource_durable_children "src/tasknotes.erl · replace children/0"

Run `bin/zev build` from `tasknotes/`. Open the same [operator shell](#accounts) with `rebar3 shell --config config/sys.config --apps crypto` and run the table install once before serving:

@snippet private_resource_durable_install "Erlang shell · tasknotes/" terminal

Expect `ok`. Exit with `q().`; start `bin/zev server` and sign in. Restart with the **same** `config/sys.config`, Mnesia directory, and Erlang node name. Alice and Bob remain signed in, and each can still access only their own todos. Login rotates the cookie and form token; logout retires them, including after another restart. The existing database already contains the accounts and todos; do not repeat account creation or replace the directory.

For a *new packaged release*, stop the development server and configure a persistent directory outside the release tree. These commands replace `config/release.config`. Save your previous configuration if you plan to reopen the first release database. From `tasknotes/`, the following commands build the release, create a private sibling directory, and open its operator shell. Set `TASKNOTES_DATA_DIR` to an **absolute** persistent path if the default sibling directory is unsuitable. Keep that path, `RELX_CONFIG_PATH`, and the release node identity fixed across upgrades and restarts. Do not put `TASKNOTES_DATA_DIR` inside `_build/prod/rel/tasknotes` or a disposable deployment directory.

@snippet private_resource_durable_release "Terminal · tasknotes/" terminal

In this **fresh release store**, run the packaged library bootstrap from [the release steps above](#deploy), then the account setup expression there, then install the session table:

@snippet private_resource_durable_install "Packaged Erlang shell · tasknotes/" terminal

Expect `ok`, exit with `q().`, and run the foreground release command from [the release steps](#deploy) with the exported configuration. A later release restart must reuse the directory, not repeat fresh account setup. Restrict file access to the application operator and [back up the SQLite database](/docs/database-operations#backups) separately from Mnesia sessions.

The default idle limit is 30 minutes and the absolute limit is eight hours; time while the app is stopped still counts. An expired session asks the browser to sign in again. If the table is missing or incompatible, startup fails with a bounded diagnostic; if storage stops during a request, the app returns a sanitized 503 rather than silently switching to memory. Restore the configured store before retrying. Restoring an older database snapshot can revive a previously logged-out cookie, so invalidate all prior cookies with a new session table or namespace when restoring a backup. This example does not check account status on every request: deleting or disabling an account in your own code must also revoke its active sessions. This path supports one Erlang node; see [durable session limits](/docs/durable-sessions).

This walkthrough uses local HTTP. Before public use, follow [HTTPS deployment](/docs/https-deployment), set `development_http => false` in `src/tasknotes.erl` before packaging, set `APP_ORIGIN` to the public HTTPS origin, and arrange persistent database storage and [backups](/docs/database-operations#backups). Configure rate limits at your public entrance to limit repeated login attempts. Adapting an existing store requires a deliberate [schema change](/docs/database-operations#schema-changes); do not run this fresh-store setup over existing data.

To save the same private todos on a PostgreSQL server, continue with [Private todos in PostgreSQL](/docs/postgresql-app). It keeps application-owned sign-in and shows verified database connections, migrations, and a release using the same saved records.

To use a Supabase project URL and API key for persistence, continue with [Private todos with Supabase](/docs/supabase). Its alternative keeps application-owned accounts; its default uses confirmed Supabase email/password accounts.
