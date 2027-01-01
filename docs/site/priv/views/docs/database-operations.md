## Backups, recovery & seed data {#backups}

Create a team called Engineering, add Ada, then restore both records into a separate SQLite file. Stop the app and all other database users before each database command. The `--offline` flag confirms that you did this. It cannot stop other processes for you. If another program still holds the database, the command changes nothing and prints `Database busy. Stop other database users before retrying.`

<h3 id="1-tell-the-commands-about-your-database">1. Tell the commands about your database</h3>

With OTP 28 or newer and a C compiler installed, run `zev new teamdesk` from your projects folder, then `cd teamdesk` and `bin/zev add data`. The commands below use the default `data/development.sqlite3` file. Leave `ZEV_DATABASE` unset while following this example.

Create two [models](/docs/models). Each record has a unique code so the app can find it even if someone changes its name.

@snippet database_maintenance_team "src/teamdesk_team.erl"
@snippet database_maintenance_member "src/teamdesk_member.erl"

Create a database module. Its **seed** function supplies starting records. It looks up each code before creating a record, so running it again preserves edits.

@snippet database_maintenance_module "src/teamdesk_db.erl"

In `src/teamdesk.erl`, replace the export line and add the callback at the end of the file. The CLI calls `database/0` without starting the website.

@snippet database_maintenance_exports "src/teamdesk.erl · exports"
@snippet database_maintenance_callback "src/teamdesk.erl · database/0"

@snippet database_maintenance_initialize "Terminal · teamdesk folder" terminal

Expect `Seed completed.` and `Schema is up to date.` The seed runs in one transaction. Return `ok` or `{ok, Value}` to commit. Other results and exceptions roll back the database changes. Keep external effects such as sending messages out of the seed.

<h3 id="2-make-a-backup-you-can-recover">2. Make a backup you can recover</h3>

@snippet database_maintenance_backup "Terminal · app stopped" terminal

Expect a verified copy in `data/backups/before-change/database.sqlite3`. The destination folder must be new. Ze'ev checks the database structure, foreign keys and schema before and after copying. Pending additions are allowed so you can back up before changing the schema.

Keep a protected copy off the machine with the matching application version. The file contains the database in plain form. Back up uploads and other external files separately.

<h3 id="3-practise-restoring-before-you-need-to">3. Practise restoring before you need to</h3>

@snippet database_maintenance_restore "Terminal · app stopped" terminal

Restore creates `data/recovery-check/` and checks the copy. Your original file, backup and app settings remain in place. The following command sets `ZEV_DATABASE` for just one schema check.

@snippet database_maintenance_check_recovery "Terminal · app stopped" terminal

Expect `Schema is up to date.` That checks the table definitions. To check the data, open `data/recovery-check/database.sqlite3` read-only in a SQLite viewer. Find `ada` in `members` and check that her `team_id` matches the `id` of `eng` in `teams`. Close the viewer before continuing.

A restore preserves IDs and edit revisions as of the backup. Later changes are absent. If you switch to the recovered file, set `ZEV_DATABASE` to its absolute path for both startup and maintenance. Ask users to reload their forms before resuming work.

<h3 id="4-target-a-packaged-deployment-explicitly">4. Target a packaged deployment explicitly</h3>

Use the installed CLI matching the stopped [release](/docs/releases#database) and the same absolute database filename you configured at startup. Substitute your deployment paths.

@snippet database_maintenance_deployment "Terminal · deployment machine" terminal

The same setup, status and seed commands work with PostgreSQL. Use [PostgreSQL tools](/docs/postgresql) for backups and recovery.

### If a command fails {#if-a-command-fails}

Check the selected file, permissions, free space and application version. A failed copy can leave an incomplete folder. Keep the original and choose a new destination. If a write loses its reply, inspect the records before deciding whether to try again.

## Change saved data safely {#schema-changes}

A **migration** changes the database structure to match the application. [Upgrading an app's dependencies](/docs/versioning#development) leaves its database unchanged. In `teamdesk/`, add an optional nickname to Ada's record without rewriting her name or team. Leave `ZEV_DATABASE` unset to change the original development file.

<h3 id="1-protect-the-current-data">1. Protect the current data</h3>

Stop all database users. Keep the current code and take a verified [backup](#backups). If you just completed the recovery exercise, use that backup.

<h3 id="2-describe-this-one-change">2. Describe this one change</h3>

Replace the member model with the following version. A field declared as `text` accepts a name or `null`.

@snippet database_schema_changes_schema "src/teamdesk_member.erl"

<h3 id="3-run-it-deliberately">3. Run it deliberately</h3>

Run the first two commands and review the plan. Expect `{add,members,nickname}`. Continue only if it matches your intended change.

@snippet database_schema_changes_run "Terminal · teamdesk folder, app stopped" terminal

Setup applies the change in a transaction. The final status should say `Schema is up to date.` With a packaged app, build the new release and specify its launcher using `--release`.

<h3 id="4-check-the-result-before-reopening">4. Check the result before reopening</h3>

Open `data/development.sqlite3` read-only in your SQLite viewer. Check Ada's saved name and team. The new `nickname` column contains `NULL` for existing members. Their IDs and revisions are unchanged. Close the viewer before restarting the app.

### If the change fails {#if-the-change-fails}

A required field needs a safe default for existing rows. For a rename, plan how to copy values before retiring the old column. If the command names a changed column, check its type, default and constraints against the last working model. If a column is missing from the model, restore its declaration before planning how to move the data. If recovery is necessary, use the matching previous release to restore the backup to a new folder. Verify the copy before switching `ZEV_DATABASE`.

## Move data across models once {#opening-balances}

An old ledger holds $75 in unallocated money and $25 in a category. The new bank balance must be $100. Subtracting the category still leaves $75 available.

For patches to rows of one model, use `zev_backfill:plan/5` and `zev_backfill:apply/2`. When the change creates related rows, the [ledger example](https://github.com/hegyessy/zev/blob/main/experiments/ledger/ledger_opening.erl) uses an application function and a small table of completed migrations. Run it offline, outside the code that reads a page.

1. Stop other database users, [back up](#backups) and apply the additive schema change. Keep the old balance column. The example expects empty bank and entry tables. If planning or applying returns `{error, existing_balances}`, investigate the existing rows before proceeding.
2. With the store open as `Db`, run `{ok, Plan} = ledger_opening:plan(Db).` Review the name, owners, proposed bank totals and category openings in cents. Keep this snapshot in trusted code. Planning writes nothing.
3. Run `ledger_opening:apply(Db, Plan).` The transaction inserts a unique name, checks the full plan again, writes one bank per owner and one opening per bank and category, then sets each owner's `main_cents` to zero. Category balances stay in place. A changed selection or revision returns `{error, stale_plan}`. Review a fresh plan. Any failure before commit rolls back the marker and all owners together.
4. Expect `{ok, Marker}` with the owner count. Check balances and entries per owner before reopening. A repeat returns `{error, already_applied}`. If the commit reply is lost, reopen and inspect `zev_store:all(Db, ledger_opening)` for `ledger.opening_balances.v1` before attempting recovery. Keep the history and never reuse a name.

Both plans must fit in memory. For larger ledgers, adapt the example to use fixed owner ranges. Filter both the source query and the empty bank and entry checks to the same range, and give each range its own name. Each range commits separately. Keep writers stopped, verify completed ranges and resume at the first missing one. Restoring the verified backup rolls back the whole upgrade.

To try the [tests](https://github.com/hegyessy/zev/blob/main/experiments/ledger/ledger_tests.erl) on disposable SQLite databases, run `rebar3 compile` then `escript experiments/ledger/run` from the Ze'ev repository root. Expect the opening, rollback, stale plan and [transfer form](/docs/forms#operations) tests to pass.

The [ledger walkthrough](https://github.com/hegyessy/zev/blob/main/experiments/ledger/README.md) shows how to preview an allocation and load its history with the same account restrictions. Run `experiments/ledger/verify` for the standalone SQLite check. On macOS with Apple container 1.5+ running and OpenSSL installed, run `escript scripts/test_postgres --ledger` for the same checks on disposable PostgreSQL. Both use a second connection to check rollback and concurrent changes.
