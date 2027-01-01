A saved member is an Erlang map. Match its fields directly and keep the original map for the next edit. The store adds an integer `id` and a revision under `'__meta__'`. The revision tells you whether someone else has saved a newer version.

## Add it {#add}

Follow [Data stores](/docs/state) to build `your_app` with a member model and prepare the database. From `your_app/`, start `bin/zev server` if it is stopped. Run the first three examples in order at the same Erlang prompt. End each expression with a period.

## Use it {#use}

`Run` borrows a connection for each call. Keep the returned row after the connection goes back to the pool. Try renaming Ada twice from the same original row.

@snippet record_update "Erlang prompt · your_app"

The first update returns the renamed member. The second returns `{error, conflict}` because it uses the older revision. Fetch the latest row and let the person review their draft before saving again.

Read just the matching members in name order. A page includes the rows and either `done` or a continuation for the next call.

@snippet record_query "Erlang prompt · your_app"

On a fresh database the list contains one name, `Ada Lovelace`. Search matches a literal, case-sensitive substring in any listed text field. A blank search matches everything. The ID breaks ties. Keep continuations within trusted Erlang code. Generated pages pass only the last numeric ID in the URL and rebuild the query for each request.

### Which names appear most often? {#summary}

Two members can share a name. Before contacting them, find the ten most common names and the first member ID for each. Use `group_by` to get one row per name. The keys you choose in `select` become fields in each result.

@snippet record_summary "Erlang prompt · your_app"

On a fresh database, `Names` contains one map with Ada Lovelace's name, `members => 1` and `first_id => 1`. The last expression shows `#{queries => 1, repeated => []}`. The database did the counting in one request.

You can trace a whole page's data function the same way. Check `repeated` for a lookup that runs once per member. If the model declares a relationship, try loading it with `include` and compare the counts. Tracing runs the function once, including any writes.

### Keep each person's records private {#scope}

For a multi-user app, use `zev_store` and the SQLite or PostgreSQL adapter from the same release. In this separate ledger example, each `category` has an `owner_id`. Each `entry` references a category by `category_id` and declares `relationships => #{category => {belongs_to, category_id}}`. Here are one person's categories and entries.

@snippet record_owner_queries "src/ledger.erl · explicit filters"

A filter selects rows for one query. It leaves the children loaded by `include` unrestricted. To apply the rule throughout the handler, pass a [scoped store](/docs/glossary#scoped-store). Run `zev:browser()` and your [sign-in check](/docs/private-todos#authenticate) before this middleware borrows a connection.

@snippet record_scope "src/ledger_db.erl · assign/2"

The same reads become `zev_store:all(Store, category)` and `zev_store:all(Store, entry)`. Extra filters narrow the results. Pages, reports, related records, transactions and snapshots keep the restrictions. Looking up someone else's record returns `not_found`. Naming a model that has no rule raises `{unknown_model, Model}`, the same error a misspelled model name raises on any store.

`zev_store:create(Store, category, #{name => ~"Food"})` supplies the owner automatically. A conflicting owner returns `{error, forbidden}`. Supply `category_id` when creating an entry. The `through` rule checks that the owner can access that category. Moving an entry checks both its current and proposed categories. Other foreign keys need their own access checks.

Suppose Alice opens an entry and loses access to its category before she saves. Updating or deleting the old row through her scoped store returns `{error, conflict}`. The same result can mean a stale revision or an inaccessible destination. Fetch the row again through Alice's scope before offering another edit. See [one form for new and saved categories](/docs/models#record-form).

## Limits {#limits}

Declare every model the handler needs. The scope applies only through that handle and blocks native SQL and administration. Keep the unrestricted store private. Enforce rules shared with other writers in the database. A unique field stays unique across all owners.

A filter on an empty list, such as `{id, in, []}`, matches no rows. `zev_store:all/3` returns `{ok, []}`, so a list of IDs you collected needs no special case when it is empty. `{Field, ne, Value}` leaves out rows where the field is `null`, as SQL does. To include them, read the rows matching `{Field, eq, null}` in a second query.

Omitting a field on update preserves it. Use `null` to clear an optional field. Always fetch the original row on the server and check the submitted revision.

If several operations must succeed together, use `zev_store:transaction/2` and pass its handle to each call. Return `ok` or `{ok, Value}` to commit. Other results roll back the transaction. If the connection fails during commit, check the saved state before retrying. The write may have succeeded.

## Go further {#next}

[Follow a browser edit in the Erlang shell](/docs/fieldnotes-records#shell) using the running Fieldnotes app.

See [models and validation](/docs/models), [generated forms](/docs/fieldnotes-records) and [connection supervision](/docs/state).
