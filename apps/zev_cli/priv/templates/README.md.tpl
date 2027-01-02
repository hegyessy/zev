# @@APP@@

Built with **Ze'ev**, a web framework for Erlang. During 0.x development,
minor releases can change APIs. Check the [upgrade guide](https://hegyessy.github.io/zev-docs/docs/versioning/#development)
before updating this app.

## 1. Install Ze'ev if needed

If `zev --version` already works, continue to step 2.
Otherwise, with [Homebrew](https://brew.sh/) installed, run:

```sh
brew tap hegyessy/tap
brew install hegyessy/tap/zev
```

Homebrew installs Erlang and rebar3 too.

## 2. Start your app

Open a terminal in this project's folder and run:

```sh
zev server --port 4000
```

The first run downloads the libraries your app needs. When the startup URL
appears, open **http://127.0.0.1:4000/**. You should see your welcome page.
Keep this terminal open while using the app.

To stop the server, type `q().` and press Enter.
For editor tasks or scripts, use `zev server --no-shell --port 4000`;
it needs no terminal input and stops cleanly with Ctrl-C or SIGTERM.
With `--no-shell`, use `--port 0` to choose a free port and print its address.
Keep both `bin/zev` and `bin/zev.escript` in Git.
Use the installed `zev` command or run `bin/zev` directly.

<details>
<summary>What is the Erlang shell?</summary>

It is an interactive place to run Erlang code. You will see a prompt such as
`1>` after starting the server. Commands beginning with `zev` belong in
your normal terminal. Use `q().` to leave the Erlang shell first.

</details>

## 3. Make it yours

| File | What to edit |
| --- | --- |
| `priv/views/home.mustache` | Welcome page HTML |
| `priv/views/layouts/site.mustache` | HTML shared by all pages |
| `priv/static/site.css` | Styles |
| `src/@@APP@@.erl` | Routes and app settings |

Save an edit while the server runs to see your browser refresh.
Erlang code edits restart the app and reset data kept only in memory.
Changes to `rebar.config`, `rebar.lock`, or `.app.src` need a manual server restart.

## 4. Add a page

Stop the server with `q().`, then run this in your normal terminal:

```sh
zev generate page members/show --path /members/:id
```

This creates a page, an HTML template, and a test, and connects the page to
`/members/:id`. For example, `/members/ada` gives the page an ID of `ada`.
The generated files are yours to edit.

For a page with fixed content, run `zev generate page about --template-only`
from this project folder. This creates `priv/views/about.mustache` and
`test/@@APP@@_about_page_tests.erl`, and registers `/about` with fixed title data
in `src/@@APP@@.erl`. It uses the existing layout without a page module.
Use the ordinary page command when content depends on the request, or when you
need `--script`. Add `--dry-run` to preview either command without writing files.
With `--no-route`, register the printed route yourself; the fixed-template test
renders that route in isolation with your view and asset settings, so test your
application's route wiring and access policies separately.

## 5. Test and open the page

```sh
zev test
```

When all tests pass, start the server again:

```sh
zev server --port 4000
```

Open **http://127.0.0.1:4000/members/ada** to see the new page.

## 6. Stop the server

Go back to the terminal where `zev server` is running. At the Erlang prompt
(such as `1>`), type this and press Enter:

```erlang
q().
```

Include the final full stop. The server stops and your normal terminal prompt
returns. You can now run commands such as `zev test` or close the terminal.
To start the app again, run `zev server --port 4000` from the project folder.

## 7. Find your way around the project

Open the **whole project folder** in your editor. Everyday development includes
Erlang code in `src/`, HTML templates in `priv/views/`, and styles and browser
JavaScript in `priv/static/`.

Run `zev generate page members/show --path /members/:id --script` to add a
page with its own browser module in `priv/static/pages/members/show.js`.
Its page module resolves the script with `zev_assets:url/2`; the shared layout's
`{{{head}}}` slot includes it only on that page. The generated example passes
server text through an escaped `data-title` attribute and reads it with
`page.dataset.title`. Display browser text with `textContent`.

```text
@@APP@@/
  src/                 Erlang code: routes, page handlers, and app logic
  priv/
    views/             HTML templates
      layouts/         Shared page HTML, such as the header and footer
    static/            CSS, browser JavaScript, images, and fonts
  test/                Automated checks for your app
  .agents/skills/      Optional Codex project guidance
  .claude/skills/      Optional Claude Code project guidance
  Dockerfile           Build a Linux release image and run it as user app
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
- Edit `src/@@APP@@_home_page.erl` for the data sent to the template.
- Edit `test/@@APP@@_home_page_tests.erl` for checks of its behavior.

`priv` is Erlang's conventional folder for supporting files. Files in
`priv/static/` are served to the browser; templates in `priv/views/` are used
by the server to produce HTML. You can add JavaScript, image, and font files
to `priv/static/` as you need them.

## Work with Codex or Claude Code

The optional `zev-app` skill provides project guidance for an assistant. New apps
include both `.agents/skills/zev-app/` for Codex and `.claude/skills/zev-app/` for
Claude Code unless you selected `--skills codex`, `--skills claude`, or
`--skills none` when creating the app. Your app runs without either skill.
Commit installed skill folders with the project.

Open this whole project folder in your assistant and start a fresh session after
installation. Ask: “Use the zev-app skill to add a members page at /members/:id,
edit its template, and test its response.” Review the resulting code and tests,
then run `bin/zev test` in your terminal.

To add guidance later, run from this project folder:

```sh
bin/zev skills install --dry-run
bin/zev skills install
```

The default is both assistants; add `--skills codex` or `--skills claude` to
choose one. To refresh installed copies from this project's pinned CLI, run
`bin/zev skills update --dry-run`, review the plan, then `bin/zev skills update`.
This does not upgrade app dependencies. After an app dependency upgrade, run
it again to use the newly pinned CLI's guidance.

To remove guidance, preview with `bin/zev skills remove --dry-run`, then run
`bin/zev skills remove`. Update and remove default to already installed targets;
neither adds a missing target. Add `--skills codex`, `--skills claude`, or
`--skills both` to select targets. Commands report changed files or no changes.

If a managed file was edited or deleted, the command refuses changes. Back up
your edits, then restore the installed files from version control before retrying.
For an existing custom `zev-app`, move the whole folder aside before installing.
There is no force option. Extra custom files and existing `AGENTS.md` and
`CLAUDE.md` are preserved. See [Codex skills](https://learn.chatgpt.com/docs/build-skills)
and [Claude Code skills](https://code.claude.com/docs/en/skills) for discovery controls.

## Save your work

Include `rebar.lock` when you commit your app to Git. It records the exact
library versions your app uses. The generated `.gitignore` already excludes
`_build/`, where downloaded libraries and built files live. It also excludes
`.env` and `.env.*` local settings files, while allowing `.env.example`. Keep
only placeholder values in that example, never real credentials. Local settings
files are not loaded automatically.

## Add optional libraries

From this project folder, preview the setup you need.

- Run `bin/zev add sessions --dry-run` for [sessions and form protection](https://hegyessy.github.io/zev-docs/docs/sessions/).
- Run `bin/zev add data --dry-run` for [SQLite storage](https://hegyessy.github.io/zev-docs/docs/state/).
- Run `bin/zev add html --dry-run` for [HTML in Erlang](https://hegyessy.github.io/zev-docs/docs/html/).

To apply a preview, rerun that command without `--dry-run`, then run `bin/zev build`.
For a map of the documentation at this app's original version, see the
[documentation index](https://github.com/hegyessy/zev/blob/v0.16.0/docs/README.md).

Each guide shows which files to edit, how to build, and how to configure the
library. Use the same version as this app's other Ze'ev dependencies.

## More commands

Run these in your normal terminal, from the project folder:

| Command | What it does |
| --- | --- |
| `zev help` | Lists commands and options |
| `zev generate page about --dry-run` | Previews files without creating them |
| `zev build` | Checks and compiles your code |
| `zev server --port 4000 --no-browser-reload` | Watches files without refreshing the browser |
| `zev release` | Builds a deployable app for this computer's operating system and architecture |

## Start and stop a packaged app

Build with `zev release`, then start the packaged app:

```sh
_build/prod/rel/@@APP@@/bin/@@APP@@ foreground
```

From a second terminal in the same project folder:

```sh
_build/prod/rel/@@APP@@/bin/@@APP@@ rpc erlang node
_build/prod/rel/@@APP@@/bin/@@APP@@ stop
```

The node should be `@@APP@@@localhost`. `config/vm.args` gives the release a
stable identity and binds its Erlang control listener to this computer. The web
listener has separate settings. Keep that identity stable if you add Mnesia.
Run both commands as the user who started the release. A random cookie in
that user's `~/.erlang.cookie` protects control.

Run the installed `zev doctor` for version and environment diagnostics, including
when application code does not compile. It evaluates trusted project config scripts.
See the [command reference](https://hegyessy.github.io/zev-docs/docs/cli/) for
supported commands and flags.

If you installed Erlang and rebar3 yourself, the project also includes `bin/zev`
for running these commands without a global Ze'ev installation.

## Build a Linux container

The generated `Dockerfile` builds your OTP release inside Linux and runs it as
user `app` (UID/GID 1000). Follow the [Docker and containers guide](https://hegyessy.github.io/zev-docs/docs/docker/)
for local port publishing, logs, orderly shutdown, and persistent data. Your app reads `BIND_IP` explicitly;
its normal default is `127.0.0.1`, while the image sets `0.0.0.0`. `PORT` selects
the web port. Keep runtime secrets and writable database storage outside the image.

## Generate application files

```sh
bin/zev g route health --path /health --dry-run
bin/zev g template cards/member --dry-run
bin/zev g model team name:text active:boolean --dry-run
bin/zev g resource book title:text year:nullable_integer --path /books --dry-run
```

These commands preview changes. Remove `--dry-run` to apply one plan.
For models/resources, follow `docs/generated/NAME.md` for dependencies and wiring.
Resource URLs are explicit, browser forms use session/CSRF protection, and database
setup remains an explicit operation. Run `bin/zev help` for types and options.
