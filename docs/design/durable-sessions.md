# Durable sessions

Introduced in v0.1.0-alpha.7. Memory remains the default.

## User scenario and scope

Alice saves her name, the application restarts, and the same browser still
remembers her. She chooses **Forget me**, the application restarts again, and
even replaying her old cookie cannot recover the retired session. Applications
that supply authentication can use the same lifecycle for login and logout.
The demo itself has no accounts or authentication.

`zev_session_mnesia` is an optional implementation of `zev_session_store`.
Routes, CSRF protection, and session middleware retain their existing contract.
Memory remains the default. The session store is independent of the SQLite and
PostgreSQL adapters for application records. Memory and Mnesia sessions share
clock-independent record validation and deadline calculations in an internal
`zev_session_record` helper. No generic storage abstraction is added:
the atomic operations and table formats serve different purposes.

This first implementation supports one Erlang node and one supervised worker
per table. It does not provide clustering, authentication, business transactions,
or a persistent browser cookie. A browser that discards its session cookie still
loses access to that session, even when its server record survives.

## Configuration and startup

The [Durable sessions guide](http://localhost:8080/docs/durable-sessions) shows
the full external application and a focused demo. Applications declare
`zev_session_mnesia` as an OTP dependency, supervise
`zev_session_mnesia:child_spec(Options)`, and select
`store => {zev_session_mnesia, Table}` in session configuration.
The trusted table atom is also the local registered worker name; a second
worker for the same table is rejected. A PID is also accepted by `request/2`.

`Options` requires `table` and supports the same five numeric settings as the
memory adapter:

| Setting | Default | Meaning |
| --- | --- | --- |
| `idle_timeout_ms` | 1,800,000 | Inactivity allowed after create, save, touch, or renew |
| `absolute_timeout_ms` | 28,800,000 | Lifetime from create or renew |
| `max_sessions` | 10,000 | Total sessions across namespaces in this table |
| `max_data_bytes` | 16,384 | Maximum external Erlang term size of the data map |
| `cleanup_interval_ms` | 1,000 | Periodic cleanup interval |

Configure `mnesia.dir` before starting Mnesia, on persistent storage, and keep
the node identity and directory stable across restarts. Explicitly run
`zev_session_mnesia:install(Options)` once. It creates a local disk schema if
necessary and an adapter-owned `ordered_set` table with `disc_copies`.
Installation can be repeated without resetting sessions. It neither migrates
an incompatible table nor overwrites another adapter's table.

Normal startup never creates tables or silently chooses another backend. It
validates the table layout, schema version, local disk placement, and metadata.
Missing/unavailable tables report `session_store_not_ready` with
`table_unavailable_run_install`; incompatible tables or a nonlocal schema use
`incompatible_table_or_nonlocal_schema`. Missing metadata reports
`session_store_metadata_missing`. Fix the configured directory, install, or
schema deliberately rather than deleting data to get the application started.

## Persisted time and expiry

Session rows persist absolute and idle deadlines in Unix milliseconds.
Restarting does not reset either deadline; downtime counts when the machine's
wall clock is accurate. Loads do not extend idle lifetime. Save and touch extend
the idle deadline up to the existing absolute deadline; renewal starts a new
lifetime and rotates both credentials through the existing middleware.

During a worker's lifetime, each clock sample is the greater of wall time and
the previous logical time plus elapsed monotonic time. Every successful
transaction persists that time as a high-water mark. A forward clock jump can
expire sessions early. A backward jump cannot move time backward or freeze
expiry in the running worker. Monotonic readings themselves are never persisted.

At worker startup, wall time must be at least the persisted high-water mark.
Otherwise startup fails with `session_store_clock_behind`. Verify the host clock.
A temporary forward jump can put the watermark ahead of correct time. Keep
the worker stopped until wall time catches up. To recover sooner, stop all
users of that store, install a fresh table under a new name, update both the
supervised worker and the middleware store reference, and restart. This signs
everyone out. Retire the old table permanently. Changing only the namespace
or rerunning installation cannot clear the watermark. Never lower it or copy
old sessions into the new table, since that could revive expired credentials.
This detects rollback behind the last observed time, not every possible clock
error while the machine was off. Correct elapsed downtime ultimately requires
a trustworthy host clock. Disk snapshots restored from the past likewise cannot
prove which sessions were later revoked: treat session backup restoration as
a credential invalidation event, using a fresh table or namespace.

Changing configured timeouts does not rewrite persisted deadlines. A subsequent
save/touch uses the new idle limit but preserves the row's original absolute
deadline; new and renewed sessions use both new settings. Reducing capacity
does not evict visitors; creation fails until the count falls below the bound.
Reducing the data-size limit constrains future creates, saves, and renewals;
it does not rewrite or discard existing session values.

## Atomic operations and acknowledgment

The single table contains session rows, an ordered expiry entry per session,
and one metadata row with the count and high-water mark. Each transaction takes a
transactional write lock on the table before sampling expiry and updates all affected rows together.
Renewal deletes the old row and creates the new row in that same transaction.
Version checks reject stale saves/renewals, a stale touch of a live row changes
nothing, and retirement cannot be undone by a late conditional write. The middleware generates fresh random
identifiers; applications must not deliberately reuse retired keys.

The worker acknowledges results only after `mnesia:sync_transaction/3` and
`mnesia:sync_log/0` succeed. This includes loads and conflicts that may remove
expired rows or advance time. Erlang documents the separate
[transaction and local log-sync operations](https://www.erlang.org/doc/apps/mnesia/mnesia.html#sync_log/0).
The guarantee assumes the filesystem and storage honor synchronization; process
crash tests cannot establish physical power-loss or faulty-storage behavior.

A request has a five-second queue/transaction-entry deadline. An expired queued
mutation is rejected. Once a write has begun, a caller timeout, disk-sync error,
or connection loss can leave its outcome uncertain. The public result is
`{error, unavailable}` (HTTP 503 through middleware), not a claim that nothing
was written. Do not automatically repeat the HTTP handler or switch to memory.
Mnesia can retry an aborted, side-effect-free transaction for lock contention
(at most five retries); the adapter does not replay committed operations.
An in-progress disk operation is not forcibly cancelled by the caller timeout.

### Queued reads: October 2026 update

Source-only after v0.2.0: up to 128 already queued loads share one transaction
and log flush. The first load sends a message to the end of the worker's mailbox;
loads ahead of that message join the group. There is no timer or deliberate wait
for more traffic. Reaching the limit flushes immediately. Mutations and periodic
cleanup flush earlier loads before running, preserving request order. Each load
keeps its own entry deadline, so a stale request cannot reject a healthy neighbor.

The group shares one expiry sample taken after the table lock and bounded
cleanup. All replies follow the successful log flush. Loads still do not extend
idle lifetime. Isolated reads still require a transaction and flush: acknowledging
a later clock observation without persisting it would allow a crash followed by
clock rollback to go undetected. The API, options, stored format, and startup
clock policy are unchanged.

## Bounds, cleanup, and data handling

Each transaction and periodic cleanup removes at most 128 expired entries using the
ordered expiry keys. Access to an individual expired session also removes that
row. Expiry is enforced on access independently of cleanup; an expired row can
never become live merely because cleanup has not reached it. Each touch replaces
the previous expiry entry, so the index does not grow with request count.
Expired rows not yet cleaned can temporarily occupy capacity; no live session
is evicted to make room. Table size is at most two rows per session plus metadata.

The worker serializes requests and syncs the log for each transaction, including
each group of loads. Read-heavy concurrent traffic can share that cost; sparse
traffic and frequent mutations form smaller groups. Throughput and disk latency
require measurement on the intended deployment before high-traffic use.
Session limits bound stored data, not the incoming mailbox or request rate.

Only identifier hashes are stored, along with namespaced keys, session data,
CSRF tokens, and deadlines. Store portable application values rather than
process identifiers or functions whose meaning depends on a running VM.
The worker hides queued messages from routine process inspection and redacts
OTP status/crash reports. Backend exceptions return sanitized reasons.
Mnesia tables, disk files, logs, and backups contain sensitive session data;
trusted application code and host access remain outside this protection.
This adapter does not encrypt storage or securely erase old disk-log bytes.

## Verification

`rebar3 eunit --application zev_session,zev_session_mnesia` runs the same shared
black-box contract against both stores, plus clock changes, concurrent capacity
and retirement, missing/incompatible tables, outages, worker restart, queue
deadlines, redaction, and bounded cleanup. The shared contract lives in
`apps/zev_session/include/zev_session_store_contract.hrl` so external adapters can
include it without depending on another package's compiled test modules.
Queued-read checks also count flushes for a known burst and cover ordering around
save, renewal, and revocation, entry deadlines, and expiry after a lock wait.

`escript scripts/test_durable_sessions` builds the displayed application
outside the umbrella against a temporary local package registry. It
checks cookie/CSRF behavior, acknowledged saves and revocation across graceful
and forced process termination, and separate-process store lifecycle/expiry.
The lifecycle check also acknowledges a group of reads at a simulated future
clock value, terminates the VM, and requires the next VM to reject startup behind
that persisted time.
`escript scripts/test_distribution --packages zev_session_mnesia,zev_session`
checks independent installation, package boundaries, and contract tests.

The local walkthrough uses `escript scripts/durable_sessions`; all demo source is
copied from the same snippets displayed in the guide. The external guide uses
coordinated package versions; tests use a temporary local registry and never an
existing demonstration database.

Add `--browsers chromium,webkit --screenshots /tmp/zev-durable-screenshots` to
the integration command for actual browser forms and desktop/mobile captures.
Install the pinned Deno/Playwright tools following
[Browser test tools](../contributing/documentation.md#browser-test-tools).
Set `PLAYWRIGHT_BROWSERS_PATH` to use another browser cache.
