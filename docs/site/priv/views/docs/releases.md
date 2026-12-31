## What will you build? {#prepare}

You will package your app, run it locally, and stop it cleanly. A **release** is a folder containing your app, the libraries it uses, and the Erlang runtime.

Use the generated `fieldnotes` app from [Your first app](/docs/getting-started). Run commands from its folder, replacing app names in paths as needed. Stop the development server with `q().` to free its port.

## Build and start it {#build}

@snippet release "Terminal · fieldnotes folder" terminal

Fix test failures before packaging. Expect passing tests, then a release in `_build/prod/rel/fieldnotes/`. `foreground` keeps it running in this terminal. Open the printed URL; your pages should appear.

To stop the release, open a second terminal in `fieldnotes/`. Run `_build/prod/rel/fieldnotes/bin/fieldnotes rpc erlang node` and expect `fieldnotes@localhost`. Once you have identified it, run `_build/prod/rel/fieldnotes/bin/fieldnotes stop`. The first terminal returns to its prompt.

To use another port, start with `PORT=4000 _build/prod/rel/fieldnotes/bin/fieldnotes foreground`. After source changes, rebuild with `zev release` and restart.

<details class="explainer"><summary>What must I copy to the server?</summary><p>Keep the whole release folder together. Build for the server’s operating system and processor architecture. Development tools and automatic reload are excluded. Release settings are in <code>rebar.config</code>, under <code>relx</code>.</p></details>

For a Linux image built from source, continue with [Docker and containers](/docs/docker). The generated recipe builds the release inside Linux and runs it as a non-root user.

## Before moving to a server {#hosting}

The default listener accepts connections only from the same machine. Follow [HTTPS deployment](/docs/https-deployment) to configure a public HTTPS address and private app listener. Arrange for your host to keep the release running.

Keep database files outside folders replaced during updates. For generated resources, follow [Database in a release](#database) below.

## Stable local identity {#stable-local-identity}

A **node identity** names a running Erlang system. Generated apps include `config/vm.args`; replace `your_app` with your app’s name:

@snippet release_control_01 "config/vm.args"

This fixes the name at `your_app@localhost` and keeps Erlang control connections local. Run control commands on the same machine or inside the same container. Website access is configured separately.

A **cookie** is the password for that control connection. `config/cookie.sh` creates a random one in `~/.erlang.cookie` before the first start, readable only by the user running the release. Run control commands as the same user. Give the release its own user account on a shared server, with a home folder it can write to.

The first start prints “No cookie is set or found” because the file does not exist yet. Control commands work once the app is running.

If that user already has a `~/.erlang.cookie`, the release keeps it. Erlang’s own cookies can be worked out by others on the same machine. On a shared server, stop every Erlang program running as that user, delete the file, then start the release to get a stronger one.

<details class="explainer"><summary>If <code>config/vm.args</code> has a <code>-setcookie</code> line</summary><p>Stop the release with its current settings, delete the line, then rebuild and start it again. Other users on the machine can read a cookie set there in the process list.</p></details>

If either file is missing, add it. `config/cookie.sh` contains:

@snippet release_control_cookie "config/cookie.sh"

Include these entries in the existing `relx` list in `rebar.config`, then rebuild:

@snippet release_control_02 "rebar.config · relx entries"

## Start, identify, and stop {#start-identify-and-stop}

From your app folder, start with the packaged settings or an absolute configuration override:

@snippet release_control_03 "Terminal · app folder" terminal

Omit the `export` line when using packaged settings. In a second terminal in that folder, use the same configuration:

@snippet release_control_04 "Second terminal · app folder" terminal

Before stopping, check that the reported node and operating-system process ID identify your release. `stop` waits for orderly shutdown; the website should become unavailable. For `fieldnotes`, the command is `_build/prod/rel/fieldnotes/bin/fieldnotes stop`. A release started with `console` also accepts `q().`.

<details class="explainer"><summary>Overriding control settings</summary><p>If using <code>VMARGS_PATH</code>, supply the same absolute path for database setup, startup, and control. Leave <code>RELX_COOKIE</code> unset so control commands read the same cookie file as the release.</p></details>

## Database in a release {#database}

A generated resource uses SQLite. Set `ZEV_DATABASE` to an absolute filename on persistent storage that the release can write. Use the same path for setup and startup. Otherwise the development default, `data/development.sqlite3`, depends on the current working directory.

For a fresh database, stop the app and all other processes using the file. From the app folder, replace the example path and `your_app` with your own values. Use an installed CLI matching your release.

@snippet database_setup_deployment_offline "Terminal · app folder, release stopped" terminal

Expect `Schema is up to date.` These commands use the packaged code without starting the website. On another machine, use the full path to the copied release’s `bin/your_app`. The `--offline` flag confirms that you stopped the app.

Keep `ZEV_DATABASE` exported in the terminal that starts the release. If the app uses the generated browser sessions, also set `APP_ORIGIN` to the public HTTPS address, for example `export APP_ORIGIN=https://app.example.com`.

@snippet database_setup_deployment_start "Terminal · start the release" terminal

In another terminal, check the node name before stopping the release.

@snippet database_setup_deployment_stop "Terminal · identify and stop" terminal

Restart with the same database filename to keep your records. When a new version changes a model, review [Database operations](/docs/database-operations) before applying the change.

## Troubleshoot release control {#compatibility}

<span id="fresh-database-for-this-alpha-change"></span>
<span id="why-hostname-based-control-failed"></span>

If HTTP works but release control fails, check the node name, configuration, cookie, and control connection. The `@localhost` default avoids dependence on the machine’s hostname.
