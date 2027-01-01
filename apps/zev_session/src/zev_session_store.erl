%% Adapter boundary. All mutation and expiry checks must be atomic.
-module(zev_session_store).
-moduledoc """
Session-store behaviour and exception boundary.

Supervise stores independently of requests. `request/2` must atomically check
mutations, versions and expiry; stale touches/saves must never restore expired,
revoked or renewed credentials. Durability is adapter-specific. The shared
`apps/zev_session/include/zev_session_store_contract.hrl` tests this, and how
`zev_session:middleware/1` answers overlapping requests, without a web server.

`call/3` converts backend exceptions to unavailability, hides potentially secret
exception arguments, and never retries.
""".
-compile(warn_missing_doc).
-export([call/3]).
-export_type([snapshot/0, key/0, operation/0, reply/0]).

-doc """
Namespace plus SHA-256 identifier hash, never raw cookie ID. Built-in stores accept namespaces of 1 to 128 bytes and 32-byte hashes.
""".
-type key() :: {binary(), binary()}.
-doc """
Snapshot: positive version, data map and CSRF token. Built-in stores create version 1, increment on save, preserve on touch.
""".
-type snapshot() :: #{version := pos_integer(), data := map(), csrf := binary()}.
-doc """
Atomic operation:

- `load`: live snapshot or `not_found`, without extending expiry.
- `create`: version 1 with supplied data/token; existing key conflicts.
- `save`: compare version, replace data, increment version, extend idle expiry.
- `touch`: extend idle expiry of a live key whose version matches, retaining
  the version. A live key with another version is left unchanged and its
  current snapshot returned: the save that moved the version already extended
  it, so a request that only read is not failed by a parallel save.
- `renew`: compare old version, atomically replace old key with new data/token
  and fresh lifetimes.
- `revoke`: remove a live key without version comparison; missing/expired conflicts.

Save/touch respect absolute expiry. Built-in stores require data maps within the
configured external-term-size limit and 64-byte binary tokens for create/renew.
""".
-type operation() :: {load, key()} |
    {create, key(), map(), binary()} |
    {save, key(), pos_integer(), map()} |
    {touch, key(), pos_integer()} |
    {renew, key(), pos_integer(), key(), map(), binary()} |
    {revoke, key()}.
-doc "The result of one operation against a session store.".
-type reply() :: {ok, snapshot()} | ok | not_found |
    {error, conflict | full | too_large | unavailable | invalid}.

-doc """
Handles `operation/0` using the store reference from `{Module, Reference}`.
Return `{ok, Snapshot}` for load/create/save/touch/renew, `ok` for revoke,
`not_found` for absent/expired loads. Mutations on missing/expired keys conflict,
as do saves and renewals with a mismatched version; only a touch tolerates one.
Other failures: `full`, `too_large`, `unavailable`, `invalid`.
No partial renewal or stale resurrection. Unavailability may follow commit;
retry is not necessarily safe.
""".
-callback request(term(), operation()) -> reply().

%% Never propagate backend exception arguments (which can contain credentials)
%% into the HTTP diagnostics boundary. A failed write is never retried here.
-doc """
Calls `Module:request(Ref, Operation)` once; returns its result unchanged. Exceptions become `{error, unavailable}` without exposing backend arguments.
""".
-spec call(module(), term(), operation()) -> reply().
call(Module, Ref, Operation) ->
    try Module:request(Ref, Operation)
    catch _:_ -> {error, unavailable}
    end.
