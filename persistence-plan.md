# Persistence adapters for Ze'ev

Base d954c43, OTP 28. On December 31 the public repository had 56 open issues
and no open pull requests. Preserve current session touch semantics pending
#9 and #14. Keep credentials out of error reports (#24), leave migration
and query semantics (#5, #42–44) alone, and avoid extending Supabase (#45).

## Decision

SQLite and PostgreSQL own a connection, reserve competing primary-key reads,
enforce references and uniqueness, and support rolling back even a failed batch
inside a transaction that the caller commits. The interface also requires schema
planning, ordered predicates, relationships and summaries. None of the proposed
paths below demonstrates all these properties. Do not implement zev_store_adapter
or put any new driver in the standard bundle.

## Ranked build plan

1. Redis or Valkey for browser sessions. Reuse zev_session_store and its shared
   contract, including expiry, compare-and-save, capacity and atomic key rotation.
   Use server time and one atomic script on a dedicated trusted primary. Scripts
   do not roll back runtime errors, so validate before changing live credentials.
   Exercise competing clients, renewal collisions and failures. No guarantee across
   failover or stale restores. This meets an existing framework need with no
   changes to middleware.
   https://redis.io/docs/latest/develop/programmability/eval-intro/
   https://redis.io/docs/latest/develop/using-commands/transactions/
2. Firestore for managed document storage. Use the REST API's exists and
   updateTime preconditions to edit a single versioned document. Test against
   the local Google emulator with a demo project, including racing writers.
   This covers a hosted service with a first-party emulator and explicit
   concurrency control. It supplies no relational foreign-key or join contract.
   https://firebase.google.com/docs/firestore/reference/rest/v1/Precondition
   https://firebase.google.com/docs/emulator-suite/connect_firestore
3. SurrealDB for versioned JSON documents. Use bound HTTP RPC query variables
   and storage-side conditions with a fresh revision on every write. Test on a
   disposable in-memory instance. HTTP RPC does not expose the stateful WebSocket
   transaction methods. We have no proof of nested batch recovery or row locking.
   https://surrealdb.com/docs/reference/protocols/rpc-protocol
   https://surrealdb.com/docs/reference/query-language/statements/update

For both document clients keep a common small API, get/create/replace/delete,
returning an opaque revision with a map. Never repair a conflict by overwriting,
retry a lost write, or turn transport failures into missing records. Start with
independent packages. Introduce a shared behaviour only after proving the two
backends agree on the same values, revisions and failure cases.

## Other candidates

4. CouchDB has native single-document revisions. Bulk writes can partially
   succeed, and replication introduces competing revisions. Revisit for offline
   applications once conflicts have a concrete consumer.
   https://docs.couchdb.org/en/stable/api/database/bulk-api.html
5. MongoDB and Atlas support atomic document filters and transactions, but
   need a BSON driver and a replica-set test fixture for multi-document work.
   DynamoDB conditional items and transaction requests need additional request
   signing and expiry policy. Neither directly supplies Ze'ev's relational boundary.
   https://www.mongodb.com/docs/manual/core/write-operations-atomicity/
   https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/transaction-apis.html
6. Supabase already has a credential-aware HTTPS client. For Neon and other
   managed PostgreSQL, prefer zev_postgres with a direct session. Transaction
   pooling can break session state. Hosted compatibility needs separate testing.
   https://neon.com/docs/connect/connection-pooling
7. Cloudflare Workers KV is eventually consistent, and Memcached CAS protects
   only one item. Neither is suitable for session rotation across keys.
   https://developers.cloudflare.com/kv/concepts/how-kv-works/
   https://docs.memcached.org/protocols/basic/

## Delivery

One independent feature branch and draft per selected adapter. Include API docs,
guide, limits, changelog and OTP 28 tests. Verify each in isolation and through
the distribution harness. Record actual engine versions and remaining gaps.
Use loopback fixtures and temporary data only. No cloud verification or release.
