-module(zev_store_adapter).
-moduledoc """
One connection, called serially by its owner. Adapters translate native values
and enforce uniqueness, references and conditional writes in storage. A failed
revision check (including a missing row) returns `{error, conflict}`.

A `save_all` runs inside a transaction. Apply its writes in order and return
all saved rows in that order. On failure, undo the entire operation even
if the caller handles the error and commits the enclosing transaction.
Report a row failure as `{error, {change, Position, Reason}}` (one-based).
Keep `busy` and `unavailable` at the operation level.

Build declared indexes after their tables and fields. Report pending
indexes as `{index, Table, Declaration}`. Changing the order of the
declarations preserves the same indexes.

Selections combine predicates with AND. A search matches a literal,
case-sensitive substring in any listed text field, ignoring nulls. Nulls sort last in both directions.
Only eq/ne with null test for absence. Other comparisons exclude null rows.
An `in` list can be empty. It then matches no row.
For `{related, Mode, Local, Table, Remote, Filters}`, match a non-null
local value to the remote key. `any` needs at least one matching row
satisfying all filters. `none` succeeds when no row qualifies. Test
existence without multiplying the source rows or loading associations.
The internal `{seek, Order, Position}` predicate matches rows strictly after
the given sort values under the same order, including the ID tie-breaker.

A summary filters rows, groups by one key, then orders and limits groups.
Its first column is the grouping key. Related columns name a target table
and field joined by that key to the target ID. A scoped summary can carry
parent predicates in its sixth element. Apply them to the left join so an
inaccessible parent contributes null values without removing the group.
Preserve null groups.
Return the requested keys and values directly, without record metadata.
""".
-compile(warn_missing_doc).
-export([map_changes/2]).
-export_type([step/0]).

-doc "A column declaration.".
-type field() :: #{type := text | date | timestamp | boolean | integer,
                   required := boolean(), unique := boolean(),
                   default => term(), references => module()}.
-doc "Validated table, field and relationship declarations.".
-type schema() :: #{table := atom(), fields := #{atom() => field()}, relationships := map(),
                    indexes => [zev_model:index()], scoped => true}.
-doc "Table definitions keyed by model module.".
-type schemas() :: #{module() => schema()}.
-doc "A proposed change to a table.".
-type step() :: {create, atom()} | {add, atom(), atom()} | {index, atom(), zev_model:index()}.
-doc "Stable ordering including the primary or grouping key.".
-type order() :: [{atom(), asc | desc}].
-doc "One comparison against an application value or page boundary.".
-type predicate() :: {atom(), eq | ne | lt | lte | gt | gte | in, term()}
                   | {related, any | none, atom(), atom(), atom(), [predicate()]}
                   | {search, [atom(), ...], binary()}
                   | {seek, order(), map()}.
-doc "An output key, its value type and the expression that supplies it.".
-type column() :: {atom(), text | date | timestamp | boolean | integer,
                   group | count | {min | max | count, atom()} | {related, atom(), atom()}}.
-doc "A validated insertion or conditional edit.".
-type write() :: {insert, map(), binary()}
               | {update, pos_integer(), binary(), map(), binary()}.
-doc "Typed inputs after model and query validation.".
-type operation() :: write()
                   | {save_all, [write(), ...]}
                   | {delete, pos_integer(), binary()}
                   | {select, [predicate()], order(), pos_integer() | infinity}
                   | {summary, [predicate()], [column(), ...], order(), pos_integer() | infinity}
                   | {summary, [predicate()], [column(), ...], order(), pos_integer() | infinity,
                      [predicate(), ...]}.
-doc "A rejected operation or storage error.".
-type failure() :: {error, term()}.

-doc "Acquire a connection in the calling process.".
-callback open(term()) -> {ok, term()} | failure().
-doc "Release the connection, discarding any unfinished transaction.".
-callback close(term()) -> ok.
-doc "Compare the requested schema to the database without modifying it.".
-callback plan(term(), schemas()) -> {ok, [step()]} | failure().
-doc "Recheck and atomically apply supported schema changes.".
-callback migrate(term(), schemas()) -> ok | failure().
-doc "Reserve a transaction. The owner serializes access until commit or rollback.".
-callback begin_tx(term()) -> ok | failure().
-doc """
Reserve a consistent view from the first read until rollback. The store
passes only select and summary operations with mode `snapshot`. Reads
by primary key must not request write locks. Optional.
""".
-callback begin_snapshot(term()) -> ok | failure().
-doc """
End the transaction. Never replay a write after an ambiguous failure.
Return `{error, busy}` only when nothing was committed. The store then calls
`rollback/1`. If that succeeds it keeps the connection and reports busy.
Any other failure retires the connection.
""".
-callback commit(term()) -> ok | failure().
-doc "Discard the transaction.".
-callback rollback(term()) -> ok | failure().
-doc """
Return a full row, deleted, a list of full rows or a list of summary maps.
Inside a transaction, serialize competing reads by primary key so a second
checkout observes the first writer's result or returns busy.
""".
-callback execute(term(), schema(), operation(), standalone | transaction | snapshot) ->
    {ok, map() | deleted | [map()]} | failure().

-doc """
Run a trusted SQL subquery with positional parameters inside the caller's
transaction. Preserve the transaction on a handled SQL error. Return
tuples in column order, using `null` for missing values.
""".
-callback select_sql(term(), binary(), [zev_model:value()]) -> {ok, [tuple()]} | failure().

-doc "Compare managed tables with the migration journal in one read-only view.".
-callback drift(term(), schemas()) -> {ok, #{atom() => [zev_inspect:difference()]}} | failure().
-doc """
Opt into scoped operations only when every predicate, including those on
summary joins, is enforced. Scoped requests carry `scoped => true` in the
schema passed to `execute/4`. Transaction reads by ID with extra predicates
must reserve the matching row until commit or rollback.
""".
-callback supports_scope() -> boolean().
-optional_callbacks([supports_scope/0, begin_snapshot/1, select_sql/3, drift/2]).

%% Validation and sequential adapters stop at the same one-based position.
-doc false.
-spec map_changes(fun((A) -> {ok, B} | failure()), [A]) -> {ok, [B]} | failure().
map_changes(Fun, Items) -> map_changes(Fun, Items, 1, []).

map_changes(_, [], _, Acc) -> {ok, lists:reverse(Acc)};
map_changes(Fun, [Item | Rest], N, Acc) ->
    case Fun(Item) of
        {ok, Value} -> map_changes(Fun, Rest, N + 1, [Value | Acc]);
        {error, Reason} -> change_error(N, Reason)
    end;
map_changes(_, _, N, _) -> {error, {change, N, invalid_change}}.

change_error(_, busy) -> {error, busy};
change_error(_, unavailable) -> {error, unavailable};
change_error(N, Reason) -> {error, {change, N, Reason}}.
