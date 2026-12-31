# Private todos with Supabase

This generated `@@APP@@` app lets people register, recover forgotten passwords,
and manage private todos. Supabase stores todos and, by default, authenticates
confirmed email/password accounts. Optional durable sessions keep users signed
in across restarts. `--local-auth` instead verifies operator-created local
accounts and uses Supabase for records only; its login has no registration or
recovery links.

The framework handles authentication, token refresh and sign-out. Your app's
configuration attaches `zev_supabase_web:middleware/1` once; protected routes
use `zev_supabase_web:require/0`. Account pages use the shared sign-in,
registration and recovery helpers and rotate the browser session. Todo handlers
receive an opaque Supabase context; application code does not unpack access
tokens. Customize the forms, messages and validation in the generated files.

Use Erlang/OTP 28+ and rebar3. The generated app already has its dependencies
and release settings configured.

## 1. Configure the app

From the parent directory, enter your generated app and make your private
configuration file. If your terminal is already in `@@APP@@/`, skip the `cd` line:

```sh
cd @@APP@@
cp .env.example .env
```

Open `.env`. Replace `SUPABASE_URL` with your fresh project's HTTPS URL, such as
`https://YOUR_PROJECT.supabase.co`. This is the project URL, not a PostgreSQL
connection string. Ensure the project's Data API is enabled.

For the default mode, replace `SUPABASE_PUBLISHABLE_KEY` with the modern
`sb_publishable_…` key and keep `AUTH_MODE=supabase`. Find values in the project's
Connect dialog or API-key settings; see [Supabase API keys](https://supabase.com/docs/guides/getting-started/api-keys).

If you generated with `--local-auth`, the example already selects
`AUTH_MODE=local`. Replace `SUPABASE_SECRET_KEY` with a server-only
`sb_secret_…` key and keep `LOCAL_ACCOUNT_DIR=data/development` for local use.
That key bypasses database ownership policies: the generated server repository
checks the signed-in owner on every operation. Keep it out of browser code,
logs and source control. Local account mode never calls Supabase Auth.

The generator writes placeholder-only `.env.example`, and ignores `.env`.
Keep real values only in `.env` or the host environment. Host environment values
take precedence. Restart the server after changing configuration.

## 2. Prepare the database and accounts

From `@@APP@@/`, inspect the plan, then explicitly apply it to your fresh
project:

```sh
bin/zev supabase setup
supabase login
bin/zev supabase setup --apply --project-ref YOUR_PROJECT_REF
```

The first command changes nothing. The apply command requires the Supabase CLI;
its login grants project-management access separately from your app's
publishable key. Do not put management credentials in `.env`.
`YOUR_PROJECT_REF` must match `SUPABASE_URL`. Matching repeat runs preserve
records; incompatible tables, policies or privileges stop setup. Normal app
startup never creates remote tables. Alternatively, paste the complete
`priv/migrations/001_private_todos.sql` into the dashboard's SQL Editor and run
it there. Custom domains and self-hosted projects use that manual path. The
fixed `zev_tasknotes_todos` table is shared by generated apps; changing the app
name does not rename it.

For default Supabase Auth, enable email/password login, public sign-up, and
email confirmation in Authentication. Set Site URL to
`http://127.0.0.1:8080` and allow the exact redirect
`http://127.0.0.1:8080/auth/callback`. Keep the default email templates. The
default email service permits approved organization addresses and very few
messages; configure [custom SMTP](https://supabase.com/docs/guides/auth/auth-smtp)
before inviting other people. Setup prints these settings; it never changes
provider account settings or sends verification emails.

For `--local-auth`, keep the server stopped and build, then open an operator
shell from `@@APP@@/`. This shell loads code without starting HTTP:

```sh
bin/zev build
rebar3 shell --apps crypto
```

At the Erlang prompt, enter the following, including the final period:

```erlang
ok = @@APP@@_db:setup(),
{ok, ~"alice"} = @@APP@@_accounts:create_prompt(~"alice"),
{ok, ~"bob"} = @@APP@@_accounts:create_prompt(~"bob").
```

Expect hidden password prompts and a final `{ok,<<"bob">>}`. Use a UTF-8 terminal
and distinct passwords of at least 15 characters. A rejected password can be
retried for that account; an existing username reports a conflict without
replacing the password. Enter `q().` to exit. Setup creates
`accounts.sqlite3` in `LOCAL_ACCOUNT_DIR`. SQLite holds usernames and password
hashes. Todos stay in Supabase. Keep the account directory private.

## 3. Test and sign in

From `@@APP@@/`, run:

```sh
bin/zev test
bin/zev server --port 8080 --no-reload
```

Expect passing EUnit tests without hosted provider calls. In default mode,
open `http://127.0.0.1:8080/register` and register Alice with an email address
you control and a password of at least 15 characters. Open the confirmation
email in the same browser and device that submitted the form; you arrive at
`/todos`. The acknowledgement does not reveal whether an account already exists.
Supabase permits at most 72 UTF-8 bytes per password; accented characters and
emoji may use several bytes each. Your project may enforce additional rules.

Create and edit a todo. In another browser profile, register Bob using another
controlled email: his list excludes Alice's todo, and Alice's direct detail URL
returns 404. Local mode instead signs in at `/login` using the `alice` and `bob`
accounts created in step 2. Local credentials are checked at sign-in.
Changing or deleting a local account does not automatically revoke its existing
browser sessions; they remain valid until logout or expiry. Use the session
invalidation procedure below when existing sign-ins must be retired.

Default mode also links to password recovery at `/forgot-password`. Submit
Alice's email, open the newest recovery email in the same browser, and choose
a new password. Recovery access cannot open private todos. After a successful
reset, sign in again; the app invalidates its other sign-ins for that account.
Single-use confirmation codes expire quickly. If a registration link returns
you to login, try signing in: Supabase may already have confirmed the email.
Register again only if the email is still unconfirmed. For password recovery, a
different browser, lost pending session or restart requires a new recovery
request. Pending flows remain temporary even with durable sessions enabled.

Open Alice's edit form in two tabs. Save one, then submit the other: expect 409,
meaning the record changed and you must open its latest version. An empty title
returns 422. Sign out: private pages redirect to login. Stop the server with
`q().`, restart it, and sign in again: remote todos retain their IDs and
revisions. Memory sessions require a new sign-in; use the option below to
retain confirmed sign-ins. If a save loses its response,
inspect your latest records before retrying.

## Optional: retain sign-ins across restarts

With the app stopped, replace `SESSION_STORE` and add these values in `.env`:

```dotenv
SESSION_STORE=mnesia
SESSION_DATA_DIR=data/development
SUPABASE_TOKEN_KEY_FILE=secrets/supabase-token.key
```

For local accounts, omit the key file. Choose a directory such as
`data/sessions` for Mnesia sessions. SQLite accounts stay in
`LOCAL_ACCOUNT_DIR`. From `@@APP@@/`, inspect and apply the local plan:

```sh
bin/zev supabase setup --sessions
bin/zev supabase setup --sessions --apply --offline
```

`--offline` confirms the app is stopped. Apply installs the browser-session
store and, in provider mode, encrypted token storage. It creates an absent
configured key file with private permissions; it never replaces an existing
key. This command does not call Supabase. Start the app, sign in, restart, and
reopen `/todos` in the same browser. Sign out, restart again, and confirm the
cookie remains signed out.

Keep the database directory, encryption key and Erlang node identity stable.
Normal sessions expire after 30 minutes idle or eight hours total; downtime
counts. Storage failures do not fall back to memory. Keep the key outside
Git and separate from database backups. A lost key or interrupted refresh may
require a new sign-in: Ze’ev does not rely on the provider’s limited token-reuse
exceptions when it cannot prove the replacement was saved. This store supports
one application node. Restoring
backups or rotating keys requires deliberate session invalidation; see the
[Supabase guide](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/supabase.mustache).

## 4. Package and run

From `@@APP@@/`, build the release:

```sh
bin/zev build
bin/zev release
```

Copy the entire `_build/prod/rel/@@APP@@/` directory to its destination.
The release has no packaged `.env`; supply configuration through the host
environment. No source checkout or rebar3 is needed on the destination.

For default mode, supply `AUTH_MODE=supabase`, `SUPABASE_URL`,
`SUPABASE_PUBLISHABLE_KEY` and `APP_ORIGIN`, then run `bin/@@APP@@ foreground`
from the release directory. Users keep the same remote records. From a second
terminal in that directory, `bin/@@APP@@ stop` stops it.

For durable release sessions, also supply `SESSION_STORE=mnesia` and an
absolute `SESSION_DATA_DIR` outside the release. Provider mode needs an existing
`SUPABASE_TOKEN_KEY_FILE` provisioned separately from database backups, or a
base64 `SUPABASE_TOKEN_KEY` containing exactly 32 random bytes. Configure only
one key source. The CLI creates a key only during the app-directory setup above;
release-console installation never generates one. Use fresh storage for the
release's named Erlang node; do not copy development's `nonode@nohost` store.
Before starting HTTP, open `bin/@@APP@@ console_clean` and execute:

```erlang
ok = code:add_paths(filelib:wildcard("lib/*/ebin")),
{ok, _} = application:ensure_all_started(crypto),
ok = @@APP@@_config:install_sessions().
```

This explicit function installs local account tables first when applicable,
then session tables. Exit with `q().` and start the release normally. On later
restarts, preserve its directories, key and node identity; startup never
installs tables.

For local mode, supply `AUTH_MODE=local`, `SUPABASE_URL`,
`SUPABASE_SECRET_KEY` and an absolute `LOCAL_ACCOUNT_DIR` outside the release.
Use a new private directory for this walkthrough. Keep the SQLite credential
file outside the release so it survives a deployment. Mnesia sessions also
require a stable node name when you enable them.

From the release directory, before starting HTTP, run:

```sh
bin/@@APP@@ console_clean
```

At that clean Erlang prompt, load packaged modules and start crypto:

```erlang
ok = code:add_paths(filelib:wildcard("lib/*/ebin")),
{ok, _} = application:ensure_all_started(crypto).
```

Then run the same `@@APP@@_db:setup()` and hidden Alice/Bob account
creation expression from step 2. Use the same usernames to retain access to
those local owners' remote todos. Exit with `q().`, then run
`bin/@@APP@@ foreground` in the same configured environment. Stop from a second
terminal with `bin/@@APP@@ stop`. Preserve the credential directory on future
restarts. Run account creation only once.

Before public hosting, follow [HTTPS deployment](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/https-deployment.md).
Set `DEVELOPMENT_HTTP=false` and `APP_ORIGIN` to your public HTTPS origin in the
host environment before starting the release. Arrange provider backups and
login rate limits. In provider mode, allow the exact `${APP_ORIGIN}/auth/callback`
redirect in Supabase and update its Site URL. Use the optional durable setup to
retain confirmed sign-ins.

## Where to go next

The generated configuration, login, ownership repository, todo forms and tests
are ordinary application files you can edit. Lists show at most 100 records;
this starter does not add pagination or search. Provider email configuration
remains an operator step; remote schema changes require the explicit setup
command or SQL Editor. You can edit the included CSS directly.

If you created this app with `--supabase --tailwind`, edit `assets/tailwind.css`
and add utility classes to the templates in `priv/views/`. Builds, tests and
releases compile the stylesheet automatically. The first build downloads the
pinned Tailwind compiler and verifies its checksum; later builds reuse it.
The packaged release serves the generated CSS without the compiler.

See the [Supabase guide](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/supabase.mustache),
[database operations](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/database-operations.md), and
[release control](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/releases.md) in the documentation source. To read the rendered guides alongside your app,
follow the [documentation site prerequisites](https://github.com/hegyessy/zev/blob/main/docs/site/README.md).
From the framework checkout's root, run:

```sh
cd docs/site
bin/zev server --port 8081
```

Open `http://localhost:8081/docs/supabase`; stop with `q().`. For manual adoption
in an existing app, open `http://localhost:8081/docs/supabase-existing` or read
the [integration reference source](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/supabase-existing.mustache).
`zev new --supabase` creates fresh apps only.
