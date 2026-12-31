Package the complete Fieldnotes app and run it with a separate persistent database. Continue in `fieldnotes/` after [Styles and page behavior](/docs/fieldnotes-assets). Stop the development server with `q().` before starting.

## Build the release {#build}

From `fieldnotes/`, check that `../fieldnotes-data/` is unused. The commands below create that folder next to your app.

@snippet fieldnotes_release "Terminal · fieldnotes/" terminal

Expect passing tests, then a release under `_build/prod/rel/fieldnotes/`. The last command creates a directory outside the release for its own SQLite file. The development database stays in place.

## Choose storage and origin {#configure}

In the same terminal, set the absolute path to the release database.

@snippet fieldnotes_release_config "Terminal · fieldnotes/" terminal

This keeps the database when you replace the release directory. Make sure the account running the app can write to `fieldnotes-data/`.

The next step sets the [origin](/docs/glossary#origin) and starts the server on port 4000. Use exactly `http://127.0.0.1:4000` in your browser so form submissions match `APP_ORIGIN`. For public use, follow [HTTPS deployment](/docs/https-deployment), use your public HTTPS origin and arrange persistent storage and [backups](/docs/database-operations#backups).

## Set up and start {#start}

In `fieldnotes/`, export `APP_ORIGIN`. Keep all database users stopped while you run both `db setup` and `db status`. Check that the schema is up to date before running the final command to start the release.

@snippet fieldnotes_release_start "Terminal · fieldnotes/, release stopped" terminal

Expect a plan for both tables and then `Schema is up to date.` The commands load the packaged libraries with the website stopped. The last command starts the release in this terminal.

Open [http://127.0.0.1:4000/](http://127.0.0.1:4000/). The styles and home button should work. Check `/hello/Ada`, `/teams/gardeners`, `/greeting` and `/interactive/Ada`. At `/members` and `/books`, expect empty lists. Create a new member and book in this release store. Save a display name at `/preferences` too.

## Identify, stop and restart {#check}

Open a second terminal in the same `fieldnotes/` folder. Run these commands **one at a time**. The first two identify the running release. Check the results before running the third command.

@snippet fieldnotes_release_stop "Second terminal · fieldnotes/" terminal

Expect the node name `fieldnotes@localhost` and the operating system's process ID for your release. The `stop` command waits for orderly shutdown. The website becomes unavailable.

In the first terminal, where `ZEV_DATABASE` and `APP_ORIGIN` remain exported, run `PORT=4000 _build/prod/rel/fieldnotes/bin/fieldnotes foreground` again. Refresh the lists and preferences. The release's member and book should remain. Its in-memory preference disappears. Stop with the same second-terminal commands when finished.

Before using the first terminal for development again, run `unset ZEV_DATABASE APP_ORIGIN`. Otherwise, development commands in that terminal will still use the release database and origin.

You have now carried one app from a generated page through live behavior, invalid forms, saved resources, browser sessions, styles and packaging. Keep the source, lockfile, external configuration and database according to their separate lifecycles. [Package a release](/docs/releases) covers deployment control and compatibility. [Docker and containers](/docs/docker) builds a Linux image from the same application source.
