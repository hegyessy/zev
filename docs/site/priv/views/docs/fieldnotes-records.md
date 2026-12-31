Keep a directory of members and a lending-library list of books. These records will survive an app restart. Continue in the same `fieldnotes/` app after [An ordinary form](/docs/fieldnotes-forms), with the server stopped.

## Generate two resources {#generate}

A **resource** describes one kind of saved record. Its model defines fields and rules. Its pages handle browser requests. The new member list starts empty. The gardeners page still uses the list in `src/fieldnotes_team_page.erl`.

From `fieldnotes/`, run the commands one at a time. Read each `--dry-run` plan before running the command below it.

@snippet fieldnotes_records_generate "Terminal · fieldnotes/" terminal

The first generator installs the matching data packages, sets up database configuration, and adds a model, page actions, path helpers, templates and tests. The second adds books to the same [database schema](/docs/glossary#database-schema) and browser route group. It keeps all earlier routes and member files.

The main new files are `src/fieldnotes_member.erl`, `src/fieldnotes_member_page.erl`, `src/fieldnotes_member_paths.erl` and `priv/views/member/`, with corresponding book files. `src/fieldnotes_db.erl` lists both models. The application exports `database/0` for offline commands and `children/0` to supervise a pool of connections while the server runs.

Generation only edits source files. You can add another model to a populated database. Stop the server, review the proposed changes and [back up the database](/docs/database-operations#backups) before applying them.

Create and edit forms share `priv/views/member/fields.mustache`. Books have their own equivalent. Change a label or field error there to affect both forms. Keep the surrounding templates' CSRF fields, edit revisions, form actions and buttons. The [CLI reference](/docs/cli#generate-resource) explains the generated files and customization flags.

## Initialize the new store {#setup}

Keep the server stopped. In this terminal, run `unset ZEV_DATABASE` to use the tutorial database at `data/development.sqlite3`. Run each command below separately. Check that the first status proposes only the new member and book tables before running setup.

@snippet fieldnotes_records_setup "Terminal · fieldnotes/, app stopped" terminal

Expect passing tests. Setup applies the plan and the next status reports `Schema is up to date.` Use `--offline` only after stopping database users. Startup checks the schema and leaves pending changes for you to apply.

Each generated browser test opens a fresh SQLite database in memory. Keep the development database outside Git and preserve it between restarts.

## Check saved records {#check}

Run `bin/zev server --port 4000`. At [members](http://127.0.0.1:4000/members), choose **Create a record**. Enter `Ada`, set active to `true` and choose **Create**. Expect a redirect to the saved detail page. Edit its name to `Ada Lovelace`, save, then search for `Lovelace` on the listing. Create and delete a second member to check deletion without removing Ada.

At [books](http://127.0.0.1:4000/books), create `The Practical Gardener`, edit its title, and return to the book list. The member listing should still show Ada. Each resource has its own model, templates and paths while sharing one store.

Open Ada's edit page in two tabs. Save a change in one, then submit the older form in the other. Expect a 409 conflict message preserving your input. Open the latest record before deciding what to submit again. A [revision](/docs/glossary#revision) identifies the version you read. Checking it prevents an older form from silently overwriting a newer save.

Save a name at [preferences](http://127.0.0.1:4000/preferences). Stop with `q().`, restart with `bin/zev server --port 4000` and reload both lists. Your saved members and books should still appear. Reload preferences. The input should be empty because the session lived in memory.

These records are **public**. Every visitor can edit them. Sessions and CSRF protect browser submissions. You still need to decide who can edit each record. Add [Sign in](/docs/auth) before using this pattern for private data. The generated model checks field types. For a rule such as requiring a nonblank member name, add and export `validate/1` in `src/fieldnotes_member.erl`.

## Explore saved records in the Erlang shell {#shell}

Watch a browser edit appear in the running app's shell. In `fieldnotes/`, start `bin/zev server --port 4000` if the server is stopped. Leave it running for this whole exercise.

At [http://127.0.0.1:4000/members](http://127.0.0.1:4000/members), choose **Create a record**. Enter `Nora Reed`, set active to `true` and choose **Create**. Use **Back to records** and add `Eli Reed` with active set to `false`. Use exactly one member with each name. If you repeat the exercise, start a fresh shell by restarting the server and edit the existing pair to those starting values.

### Find Nora {#find-nora}

Return to the terminal running the server. At the numbered Erlang prompt, enter each expression through its final period. The first two define functions. The third searches the same database the browser just used.

@snippet fieldnotes_shell_find "Erlang prompt · fieldnotes"

Expect `{ok, [Map]}`, where the map contains Nora's name, active status and ID. If you get `{ok, []}`, check spelling and capitalization on the saved page. The search matches part of a name. If you get several results, rename any extra matches before continuing. Type `f(Matches).` to forget the old value, then repeat the last line. Erlang checks an already bound variable for equality when you use it on the left of `=`.

@snippet fieldnotes_shell_get "Erlang prompt · fieldnotes"

The brackets match a list with exactly one member. The map pattern takes the saved ID from that member. Each call to `Get()` borrows a connection, reads that ID and returns the connection. Keep the ID, the returned map and the functions. Use the `Db` handle only inside the function passed to `Run`.

### How many of the two are active? {#count-active}

@snippet fieldnotes_shell_count "Erlang prompt · fieldnotes"

The filter counts only records with those two exact names. Expect two groups, `#{active => false, members => 1}` and `#{active => true, members => 1}`. The database counted both groups. To see how many database queries that took, run the same query with tracing.

@snippet fieldnotes_shell_trace "Erlang prompt · fieldnotes"

The match checks that the counts stayed the same. The last line returns `#{queries => 1, repeated => []}`. Tracing executes the function, including any writes it makes. These examples only read. Returned rows can contain private data, so check what you share.

Optionally, inspect the generated SQL. Look for `GROUP BY` and placeholders in place of the names.

@snippet fieldnotes_shell_sql "Erlang prompt · fieldnotes"

### Compare two versions {#compare-versions}

In the browser, open Nora's record, choose **Edit**, change active to `false` and choose **Save**. Back at the same prompt, read her record again.

@snippet fieldnotes_shell_edit "Erlang prompt · fieldnotes"

Expect `{true, false, true}`. The first map still shows Nora's old status. The fresh read shows her new status and a different revision. A map is a value captured at the time of the read.

See [queries and request counts](/docs/records#summary) for another example. For the full reference at the prompt, try `h(zev_store, summarize, 3).` and `h(zev_inspect, trace, 2).` Leave the shell and stop the server with `q().`

Continue with [Remember a visitor](/docs/fieldnotes-sessions). [Records](/docs/records), [Models](/docs/models) and [Data stores](/docs/state) explain the APIs behind these generated files.
