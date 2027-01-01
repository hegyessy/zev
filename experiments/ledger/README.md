# Preview and post an allocation

A ledger owner has 1,000 cents in the bank. Allocating 700 to Food would
leave 300 unallocated. If someone puts 700 into Travel first, the Food
submission must fail. The bank still holds 1,000 cents. The category
balance and its history must agree.

## Run the checks

From the repository root with OTP 28, rebar3, a C compiler and access
to Hex or a populated package cache, run

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/ledger/run
experiments/ledger/verify
```

Expect nine tests including opening balances, form conversion and the
two-connection SQLite scenario. The last command runs that scenario again
in a temporary consumer with only `zev_http` for form casting, `zev_store`,
the SQLite adapter and its dependency. It checks that the web bundle,
Live, channels and WebSocket modules are absent.

On macOS with Apple container 1.5+ running and OpenSSL installed, run
`escript scripts/test_postgres --ledger`. Expect the same standalone
scenario to pass using PostgreSQL 17 instead of SQLite. The script creates
a disposable loopback server. The test uses a fresh schema, verifies TLS
with the fixture CA and removes the schema. No application database is
required.

## Call the operation

[The test](ledger_scope_tests.erl) builds two accounts. For Alice, `Food`
is her category ID and `Alice` is the server-supplied pair of owner ID
and current permission generation. Keep both the authenticated identity
and the unscoped store handle on the server.

```erlang
Params = #{~"direction" => ~"to_category", ~"category_id" => integer_to_binary(Food),
           ~"amount" => ~"7.00"},
{ok, #{cents := 700, delta := 700}} = ledger_transfer:preview(Db, Alice, Params),
{ok, Entry} = ledger_transfer:submit(Db, Alice, Params),
{ok, #{cents := 700, entries := [Entry]}} = ledger_category:history(Db, Alice, Food).
```

This is the uncontested path. In a UI, submit the fields received on the
final request. A preview is advisory. The command recalculates against
current balances and can still succeed after a change if enough funds
remain. It never accepts a previous result as authorization.

Previously [the form](ledger_form.erl) could preview syntax with
`ledger_form:transfer(Params)`. Only `submit/3` checked funds. Reporting
code would have to repeat the owner lookup and generation check before
loading any rows. Now the server can ask for a balance preview, keep
the original submit call and use one [history query](ledger_category.erl).
Both the query and [the operation](ledger_transfer.erl) call
`ledger_owner:authorized(Store, Identity)` inside a snapshot or transaction.
It returns a handle restricted to that owner's banks, categories and
entries. The relationship load applies the entry scope too, even if a
bad import linked another owner's entry to this category.

## Write and failure rules

- Parse the direction, ID and decimal amount before taking a write lock.
  Ignore submitted owner IDs. Read the owner first and check the generation
  inside the transaction. All writers changing available funds must follow
  the same locking convention.
- SQLite takes the writer lock at transaction start. PostgreSQL uses read
  committed and locks the owner on the primary-key read. Different category
  rows still compete for the same owner's balance. The test holds that lock
  while another connection submits, expects `{error, busy}`, commits the
  Travel allocation and confirms a fresh Food request fails.
- Pass the scoped transaction handle through both writes. Propagate the
  second result. Only `ok` or `{ok, Value}` commits. The test allows only
  opening entries, sees the changed balance inside the transaction, then
  verifies the rejected transfer left no change on the other connection.
- A changed generation denies the old identity on submission and on reads.
  A hidden category looks missing. After an uncertain commit, reconcile
  with the application before retrying. This example has no durable
  operation key and cannot safely replay an ambiguous transfer.

## Why keep ordinary functions?

The [board](../../examples/board/src/board_store.erl) also validates
input, reserves a row, rechecks access and writes two records atomically.
Its second record is a receipt keyed by actor and intent. It can recognize
an identical retry. The ledger needs an owner-wide balance calculation
and a history entry for each successful allocation. A common command
wrapper would still need both applications' locking and retry rules.

[Ecto.Query](https://hexdocs.pm/ecto/Ecto.Query.html) composes query
fragments. [Ecto.Multi](https://hexdocs.pm/ecto/Ecto.Multi.html) names
transaction steps and lets callers inspect the plan. Here a scoped handle
and an included relationship express the read. Two dependent writes fit
one Erlang `maybe` expression. Keep these functions in the example.
Revisit a shared helper if several applications need the same named
failure steps or an inspectable plan. The example reads all categories
and banks for one small account and loads its selected category's full
history. Use bounded reports for larger accounts.
