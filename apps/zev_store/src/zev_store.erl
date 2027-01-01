-module(zev_store).
-moduledoc """
Relational persistence for ordinary Erlang maps. Install `zev_sqlite` for
the default file store, `zev_libsql` for a libSQL server or `zev_postgres`
for PostgreSQL. Open with a list of
`zev_model` modules. Preview with `plan/1`, then call `migrate/1` explicitly.
Model names, query structure and original records are trusted application data.
Naming a model missing from the store's list raises `{unknown_model, Model}`
from every function here, whether the name comes as an argument, in a row,
in a change or in a page continuation.
Choose writable fields before passing user input. Keep the original revision
with a draft to detect competing edits. Never replay uncertain writes.

Reads allow up to 32766 parameters across adapters. Each `in` value counts
once, even when sent as an array. A finite limit uses one parameter.
Reads also allow up to 128 predicates across filters and scopes. Count each
relationship, nested predicate and searched field once. A single `in` list
is one predicate. Pages reserve one comparison for the ID and three for each
sort key before it, even on the first page.
A summary returns up to 1664 columns: the grouping key and at most 1663
entries in `select`.
Over-budget queries return `{error, invalid_query}`.
""".
-compile(warn_missing_doc).
-export([open/2, open/3, close/1, temporary/2, temporary/3, plan/1, migrate/1, transaction/2, snapshot/2,
         scope/2, new/2, create/3, update/3, save/2, save_all/2, delete/2, get/3, all/2, all/3, page/3, page/2,
         summarize/3, load/3, maintenance/3, schema/2]).
-export_type([store/0, view/0, readable/0, query/0, filters/0, page/0, continuation/0, summary/0]).

-doc "A direct connection or one borrowing of a pooled connection.".
-type connection() :: pid() | {pid(), reference()}.
-doc "Restrictions follow a handle across callbacks, never the connection.".
-type handle() :: connection() | {scoped, connection()}.
-doc "A connection and the model definitions checked when opening it.".
-opaque store() :: {handle(), map(), none | {transaction, reference()}}.
-doc "A read-only handle scoped to a single snapshot callback.".
-opaque view() :: {handle(), map(), {snapshot, reference()}}.
-doc "A store, transaction or snapshot accepted by model queries.".
-type readable() :: store() | view().
-doc "A storage, validation, or transaction failure.".
-type failure() :: {error, term()}.
-doc "A saved record or an error.".
-type result() :: {ok, zev_model:row()} | failure().
-doc """
An equality map or a list of predicates combined with AND.
`{Relationship, any, Filters}` requires a related row satisfying all the
inner filters. `none` requires that no such row exists. With empty filters
these test whether the relationship has any rows at all.
Relationship filters may nest up to 16 levels. Deeper queries return
`{error, invalid_query}` before reaching the adapter.

`{Field, in, Values}` matches rows whose field equals one of the values.
An empty list matches no row, so a list the application computed needs no
special case. `all/3` then returns `{ok, []}`, `page/3` an empty page with
`next => done` and `summarize/3` `{ok, []}`. Inside `none`, an empty list
excludes nothing.

Only `eq` and `ne` accept `null`. They test whether the field is set. Every
other comparison skips rows where the field is null, including `ne` with a
value: `{returned, ne, Day}` leaves out loans with no return date. To
include them, read `{returned, eq, null}` in a second query and combine the
two lists. Use `snapshot/2` when both must show the same moment.
""".
-type filters() :: map() | [{atom(), eq | ne | lt | lte | gt | gte | in, term()}
                           | {atom(), any | none, filters()}].
-doc "An equality map or a list of AND comparisons, optional order, bound and associations.".
-type query() :: #{where => filters(), search => #{fields := [atom(), ...], text := binary()},
                   order_by => [{atom(), asc | desc}], limit => pos_integer(), include => [atom()]}.

-doc "Group by one field and name each calculated value or related field in the result.".
-type summary() :: #{where => filters(), group_by := atom(),
                     search => #{fields := [atom(), ...], text := binary()},
                     select := #{atom() => count | {count | min | max, atom()}
                                            | {related, atom(), atom()}},
                     order_by => [{atom(), asc | desc}], limit => pos_integer()}.

-doc "A query and the last position seen. Keep this value in trusted application code.".
-opaque continuation() :: {page, module(), query(), map()}.
-doc "A bounded list of rows and either a continuation or the end of the result.".
-type page() :: #{rows := [zev_model:row()], next := continuation() | done}.

-doc "Open a SQLite filename (or `\":memory:\"`) without changing its schema. The caller owns the linked connection and waits without a deadline as in `open/3`.".
-spec open(unicode:chardata(), [module()]) -> {ok, store()} | failure().
open(File, Models) -> open(zev_sqlite, File, Models).

-doc """
Open a connection using an explicit adapter. Invalid model definitions raise an error.

The process that opens a direct store owns its lifetime. Keep that process
alive until you close the store. A connection failure can terminate the
owner, and an owner trapping exits receives an exit message even on normal
close. Direct calls wait for the adapter to finish. Use a supervised pool
for requests that need a lease deadline.

A misspelled adapter, or one missing from the build, returns
`{error, {adapter_unavailable, Adapter}}`. If the adapter is present but the
driver it calls is not, the result is `{error, {driver_unavailable, Module}}`.
Any other exception while opening returns `{error, {adapter_failed, Adapter}}`.
These errors name modules only. They never include the connection options.
""".
-spec open(module(), term(), [module()]) -> {ok, store()} | failure().
open(Adapter, Options, Models) ->
    zev_connection:open(Adapter, Options, zev_model:schemas(Models)).

-doc """
Restrict a store to declared models after the application authorizes access.

    Store = zev_store:scope(Db, #{
        category => #{owner_id => UserId},
        entry => {through, category}
    }).

A nonempty map fixes non-null field values on reads and writes. A
`through` rule requires a visible parent via a declared `belongs_to`.
Only that relationship establishes ownership. Independent references
still follow the database's normal constraints. Invalid declarations,
cycles, paths over 16 links and repeated scoping raise `invalid_scope`.

Queries, includes, summaries and callbacks keep the restrictions. A hidden
row looks missing. Editing or deleting it, or choosing an inaccessible
parent, returns `{error, conflict}`. Conflicting fixed fields return
`{error, forbidden}`. A rule for a model missing from the store, and any
later call naming a model without a rule, raises `{unknown_model, Model}`.
A query naming a relationship target without a rule returns
`{error, invalid_query}`.

SQLite and PostgreSQL support scopes. Unsupported adapters, native SQL
and administrative requests return `{error, unsupported}`. Keep the original
handle for administration. These are application API checks. They do not
isolate arbitrary Erlang code or change database uniqueness or privileges.
""".
-spec scope(S, #{module() => map() | {through, atom()}}) -> S when S :: readable().
scope(Store, Rules) -> zev_store_scope:restrict(Store, Rules).

-doc """
Build a new record locally with model defaults, nulls and fixed scope values.
Its metadata has `state => new` and no revision. No ID is allocated. An
undeclared model raises `{unknown_model, Model}`. Supply the parent key for
a through rule.

    Category = zev_store:new(Store, category),
    Form = zev_model_form:bind(Category, [name], Fields),
    zev_store:save(Store, Form).

Pass a saved row in place of Category to edit it. Check the original revision
when fetching a fresh copy for an edit. Save revalidates the preview.
""".
-spec new(readable(), module()) -> zev_model:unsaved().
new(Store, Model) -> zev_model:initial(Model, schema(Store, Model)).

-doc "Close an idle store.".
-spec close(store()) -> ok | failure().
close(Store) -> zev_connection:call(Store, close).

-doc """
Run a function with a fresh, migrated SQLite database in memory.
The function can commit transactions and return ordinary values.
The store closes on return or exception.

    zev_store:temporary(library:models(), fun(S) ->
        {ok, []} = zev_store:all(S, library_book),
        ok
    end).
""".
-spec temporary([module()], fun((store()) -> T)) -> T.
temporary(Models, Fun) ->
    temporary(zev_sqlite, Models, Fun).

-doc """
Run on `zev_sqlite` or `{zev_postgres, Connection}`. For PostgreSQL,
pass an epgsql connection map for a disposable test database with TEMP
permission. Each run needs its own direct session. Session-local tables
isolate the models. Native SQL can still access other schemas.

Setup failures raise an error. Callback exceptions propagate. Finish
all work in the callback. Closing the store aborts outstanding work.
""".
-spec temporary(zev_sqlite | {zev_postgres, map()}, [module()], fun((store()) -> T)) -> T.
temporary(Backend, Models, Fun) ->
    {ok, Store} = case Backend of
        zev_sqlite -> open(":memory:", Models);
        {zev_postgres, Connection} -> open(zev_postgres, {temporary, Connection}, Models);
        %% A misspelled backend still holds the credentials. Keep them
        %% out of the exception.
        _ -> {error, invalid_backend}
    end,
    try
        ok = migrate(Store),
        Fun(Store)
    after
        zev_connection:discard(Store)
    end.

-doc """
List pending changes without modifying the schema. Table and column steps
come first, followed by `{index, Table, Declaration}` for each missing index.
A removed or changed field reports `{removed_field, Table, Name}` or
`{changed_field, Table, Name}` as the error reason, with a binary column name.
An incompatible index or unrecognized edit reports `{incompatible_schema, Table}`. Changes
outside the migration journal return `{error, {schema_drift, Table}}`.
Use `zev_inspect:drift/1` to identify the affected columns and indexes.
""".
-spec plan(store()) -> {ok, [zev_store_adapter:step()]} | failure().
plan(Store) -> zev_connection:call(Store, plan).

-doc """
Recheck and apply pending changes atomically. Stop other database users first.
A database locked by another connection returns `{error, busy}` without
changing the schema, as it does for `plan/1`.
""".
-spec migrate(store()) -> ok | failure().
migrate(Store) -> zev_connection:call(Store, migrate).

-doc """
Run Fun in this process using the supplied transaction handle for every call.
Return `ok` or `{ok, Value}` to commit. Other results roll back and are returned
unchanged. Exceptions roll back and propagate. A busy store rejects other callers.

`{error, busy}` means another connection held a lock, whether at the start
or at the commit. The transaction was rolled back, nothing was saved and the
store stays open. `{error, unavailable}` means the connection was lost and
retired. A commit may have been saved.
Never keep the handle or perform external side effects inside the callback.
""".
-spec transaction(store(), fun((store()) -> T)) -> T | failure().
transaction(Store, Fun) -> zev_connection:scope(Store, transaction, Fun).

-doc """
Run a report against one consistent view, established on the first read.

    zev_store:snapshot(Store, fun(View) ->
        library:overdue(View, Today)
    end).

Pass `View` to all model queries in the callback. Rows already in memory
keep their original values. Only this process can use the view. Writes
return `{error, read_only}`. Native SQL requires a transaction handle.
The result is the callback's value unless setup or cleanup fails.
Exceptions propagate. The view expires when the callback finishes.

Keep snapshots short. SQLite readers can delay writers. Nested scopes
return `{error, in_transaction}`. An adapter without snapshot support
returns `{error, unsupported}` without running the callback.
""".
-spec snapshot(store(), fun((view()) -> T)) -> T | failure().
snapshot(Store, Fun) -> zev_connection:scope(Store, snapshot, Fun).

-doc "Validate and insert a row, filling omitted fields with defaults or null.".
-spec create(store(), module(), map()) -> result().
create(Store, Model, Input) when is_atom(Model) ->
    write(Store, Model, Model, Input).

-doc "Save only the supplied changes if the row still has its original revision.".
-spec update(store(), zev_model:row(), map()) -> result().
update(Store, #{id := Id, '__meta__' := #{model := Model, revision := Rev}} = Row, Input)
        when is_integer(Id), Id > 0, is_binary(Rev) ->
    write(Store, Model, Row, Input).

-doc "Revalidate the submitted values of a `zev_model:change/2` preview and persist them.".
-spec save(store(), zev_model:change()) -> result().
save(Store, #{original := new, model := M, submitted := Input}) -> create(Store, M, Input);
save(Store, #{original := Row, submitted := Input}) -> update(Store, Row, Input).

-doc """
Save a list of change previews for one model atomically. Inserts and edits
can be mixed. Results are saved rows in input order. For example, inside
a transaction, extend every loan selected for the closure.

    Changes = [zev_model:change(L, #{due => Reopens}) || L <- Loans],
    zev_store:save_all(Tx, Changes).

An empty list returns `{ok, []}`. The store checks submitted fields again
before writing. A row error returns `{error, {change, Position, Reason}}`,
counting from one. Passing a different model returns `invalid_change` at
that position. A stale original returns `conflict`. An undeclared model
anywhere in the list raises `{unknown_model, Model}` before any write.

Passing a store starts a transaction. With a transaction handle, the
caller can handle a row error and commit earlier work. Lock and connection
failures apply to the whole operation. Never replay an uncertain commit.
""".
-spec save_all(store(), [zev_model:change()]) -> {ok, [zev_model:row()]} | failure().
save_all(Store, Changes) ->
    declared(Store, Changes),
    save_changes(Store, Changes).

%% Name a misspelled model before any change is written.
declared(Store, [Change | Rest]) ->
    case Change of
        #{model := Model} -> schema(Store, Model);
        _ -> ok
    end,
    declared(Store, Rest);
declared(_, _) -> ok.

save_changes({_, _, {snapshot, _}}, _) -> {error, read_only};
save_changes(_, []) -> {ok, []};
save_changes({{scoped, _}, _, none} = Store, Changes) ->
    transaction(Store, fun(Tx) -> save_changes(Tx, Changes) end);
save_changes(Store, [#{model := Model} | _] = Changes) ->
    Spec = schema(Store, Model),
    Prepare = fun(Change) -> prepare_change(Store, Spec, Model, Change) end,
    maybe
        {ok, Ops} ?= zev_store_adapter:map_changes(Prepare, Changes),
        {ok, Rows} ?= save_batch(Store, Model, Ops),
        {ok, [row(Model, R) || R <- Rows]}
    end;
save_changes(_, _) -> {error, {change, 1, invalid_change}}.

prepare_change(Store, Spec, Model, #{model := Model, original := new, submitted := Input})
        when is_map(Input) ->
    prepare_write(Store, Spec, Model, Input);
prepare_change(Store, Spec, Model, #{model := Model, submitted := Input,
        original := #{id := Id, '__meta__' := #{model := Model, revision := Rev}} = Row})
        when is_map(Input), is_integer(Id), is_binary(Rev) ->
    prepare_write(Store, Spec, Row, Input);
prepare_change(_, _, _, _) -> {error, invalid_change}.

save_batch({_, _, none} = Store, Model, Ops) ->
    transaction(Store, fun(Tx) -> execute(Tx, Model, {save_all, Ops}) end);
save_batch(Tx, Model, Ops) ->
    execute(Tx, Model, {save_all, Ops}).

write(Store, Model, Source, Input) ->
    write(Store, Model, schema(Store, Model), Source, Input).

write({_, _, {snapshot, _}}, _, _, _, _) -> {error, read_only};
write({{scoped, _}, _, none} = Store, Model, Spec, Source, Input) ->
    transaction(Store, fun(Tx) -> write(Tx, Model, Spec, Source, Input) end);
write(Store, Model, Spec, Source, Input) ->
    maybe
        {ok, Op} ?= prepare_write(Store, Spec, Source, Input),
        {ok, Saved} ?= execute(Store, Model, Op),
        {ok, row(Model, Saved)}
    end.

prepare_write(Store, Spec, Source, Input) ->
    maybe
        {ok, Values} ?= zev_store_scope:input(Spec, Input),
        {ok, Original} ?= zev_store_scope:current(Store, Spec, Source),
        #{errors := Errors, changes := Fields} = zev_model:prepare(Spec, Original, Values),
        ok ?= validation(Errors),
        ok ?= zev_store_scope:parent(Store, Spec, Fields),
        Revision = binary:encode_hex(crypto:strong_rand_bytes(16)),
        case Original of
            Model when is_atom(Model) -> {ok, {insert, Fields, Revision}};
            #{id := Id, '__meta__' := #{revision := Expected}} ->
                {ok, {update, Id, Expected, Fields, Revision}}
        end
    end.

validation(Errors) when map_size(Errors) =:= 0 -> ok;
validation(Errors) -> {error, {validation, Errors}}.

-doc "Delete only the version of the row you read.".
-spec delete(store(), zev_model:row()) -> ok | failure().
delete(Store, #{'__meta__' := #{model := Model}} = Row) ->
    remove(Store, schema(Store, Model), Row);
delete({_, _, {snapshot, _}}, _) -> {error, read_only}.

remove({_, _, {snapshot, _}}, _, _) -> {error, read_only};
remove({{scoped, _}, _, none} = Store, Spec, Row) ->
    transaction(Store, fun(Tx) -> remove(Tx, Spec, Row) end);
remove(Store, Spec, #{id := Id, '__meta__' := #{model := Model, revision := Rev}} = Row) ->
    maybe
        {ok, _} ?= zev_store_scope:current(Store, Spec, Row),
        {ok, deleted} ?= execute(Store, Model, {delete, Id, Rev}),
        ok
    end.

-doc "Find a row by its positive integer primary key.".
-spec get(readable(), module(), pos_integer()) -> result() | not_found.
get(Store, Model, Id) when is_integer(Id), Id > 0 ->
    lookup(Store, Model, Id, []).

lookup(Store, Model, Id, Include) ->
    case all(Store, Model, #{where => #{id => Id}, limit => 1, include => Include}) of
        {ok, [Row]} -> {ok, Row};
        {ok, []} -> not_found;
        Error -> Error
    end.

-doc "Fetch every row in primary key order.".
-spec all(readable(), module()) -> {ok, [zev_model:row()]} | failure().
all(Store, Model) -> all(Store, Model, #{}).

-doc """
Fetch rows matching all predicates. Nulls sort last. Primary key breaks ties.
Use `search => #{fields => [title, subtitle], text => Term}` to find a
literal, case-sensitive substring in any of the listed text fields.
An empty term leaves the query unfiltered. Other predicates still apply.

Use `any` or `none` with a declared relationship to test related rows.
For example, find members with no overdue loans, including new members.

    zev_store:all(Store, library_member, #{
        where => [{loans, none, [{returned, eq, null}, {due, lt, Today}]}]
    }).

Filtering does not load related rows. An explicit `include` still loads
the entire visible relationship in batches. Separate queries
may see different committed states, even inside a PostgreSQL transaction
at read committed isolation. Use `snapshot/2` for a consistent view.
""".
-spec all(readable(), module(), query()) -> {ok, [zev_model:row()]} | failure().
all({_, Schemas, _} = Store, Model, Query) ->
    Spec = schema(Store, Model),
    maybe
        {ok, Op, Include} ?= zev_store_query:compile(Spec, Schemas, Query),
        {ok, Rows} ?= execute(Store, Model, Op),
        load_all(Store, Spec, [row(Model, R) || R <- Rows], Include)
    end.

-doc """
Return one plain map per group. Filter source rows with `where`. Each map
contains the grouping key and the named values in `select`. Results have
no revision and cannot be saved as records.

    zev_store:summarize(Store, library_loan, #{
        where => #{returned => null},
        group_by => member_id,
        select => #{name => {related, member, name}, books => count, oldest => {min, due}},
        order_by => [{books, desc}]
    }).

`count` counts rows. `{count, Field}` counts non-null values. `min` and `max`
ignore nulls and return `null` when no values remain. They accept integers,
text, dates and timestamps. To include a field from a related row, name
a `belongs_to` relationship through the grouping key. A missing or hidden row gives
`null`. A null grouping key forms one group.

Order by result keys, with nulls last and the grouping key breaking ties.
`limit` bounds the number of groups returned. No matches give `{ok, []}`.
""".
-spec summarize(readable(), module(), summary()) -> {ok, [map()]} | failure().
summarize({_, Schemas, _} = Store, Model, Query) ->
    Spec = schema(Store, Model),
    maybe
        {ok, Op} ?= zev_store_query:summary(Spec, Schemas, Query),
        execute(Store, Model, Op)
    end.

-doc """
Start a query with a positive `limit` as the page size. All other options
work as in `all/3`. Load associations only for the rows on the current page.
When `next` is `done`, there were no further matches at the time of the read.
Queries that would exceed 32766 bound parameters on resume return
`{error, invalid_query}` before reading the first page.

    {ok, #{rows := Loans, next := Next}} =
        zev_store:page(Store, library_loan, #{order_by => [{due, asc}], limit => 20}).
""".
-spec page(readable(), module(), query()) -> {ok, page()} | failure().
page(Store, Model, Query) ->
    fetch_page(Store, Model, schema(Store, Model), Query, first).

-doc """
Resume with the `next` value from a previous page. The continuation holds
the original query and sort position. Use the same database and access scope.
Keep it server-side. It contains application data and grants no authorization.

Each page reads current matches strictly after the last position. Removing
an earlier row cannot skip a later one. Changing a sort key can move a row
across the boundary. Use the same `View` inside `snapshot/2` to read
multiple pages consistently. A continuation does not retain the view.
""".
-spec page(readable(), continuation()) -> {ok, page()} | failure().
page(Store, {page, Model, Query, Position}) when is_map(Position) ->
    fetch_page(Store, Model, schema(Store, Model), Query, Position);
page(_, _) -> {error, invalid_query}.

fetch_page({_, Schemas, _} = Store, Model, Spec, #{limit := Size} = Query, Position) ->
    maybe
        {ok, {select, _, Order, _} = Op, Include} ?= zev_store_query:page(Spec, Schemas, Query, Position),
        {ok, Matches} ?= execute(Store, Model, Op),
        {Rows, Next} = case length(Matches) > Size of
            false -> {Matches, done};
            true ->
                Visible = lists:sublist(Matches, Size),
                Last = lists:last(Visible),
                Keys = maps:with([K || {K, _} <- Order], Last),
                {Visible, {page, Model, Query, Keys}}
        end,
        {ok, Loaded} ?= load_all(Store, Spec, [row(Model, R) || R <- Rows], Include),
        {ok, #{rows => Loaded, next => Next}}
    end;
fetch_page(_, _, _, _, _) -> {error, invalid_query}.

-doc """
Load named associations on one saved row. Empty results are null or [].
A scoped store checks the source by ID and revision, dropping previously
loaded associations. A hidden source returns `not_found`. A newer version
returns `{error, conflict}` so an old draft cannot inherit a fresh revision.
""".
-spec load(readable(), zev_model:row(), [atom()]) -> result() | not_found.
load(Store, #{'__meta__' := #{model := M}} = Row, Names) ->
    reload(Store, schema(Store, M), Row, Names);
load({{scoped, _}, _, _}, _, _) -> {error, invalid_query}.

reload({{scoped, _}, _, _} = Store, _, #{id := Id, '__meta__' := #{model := M, revision := Rev}}, Names) ->
    case lookup(Store, M, Id, Names) of
        {ok, #{'__meta__' := #{revision := Rev}}} = Result -> Result;
        {ok, _} -> {error, conflict};
        Other -> Other
    end;
reload({{scoped, _}, _, _}, _, _, _) -> {error, invalid_query};
reload(Store, Spec, Row, Names) ->
    maybe
        {ok, [Loaded]} ?= load_all(Store, Spec, [Row], Names),
        {ok, Loaded}
    end.

load_all(_, _, Rows, []) -> {ok, Rows};
load_all(Store, Spec, Rows, [Name | Rest]) ->
    case zev_model:link(Spec, Name) of
        {Kind, Target, Local, Remote} ->
            Keys = lists:usort([V || #{Local := V} <- Rows, V =/= null]),
            maybe
                {ok, Found} ?= related(Store, Target, Remote, Keys),
                {Index, Empty} = case Kind of
                    belongs_to -> {#{Id => R || #{id := Id} = R <- Found}, null};
                    has_many -> {maps:groups_from_list(fun(R) -> maps:get(Remote, R) end, Found), []}
                end,
                Loaded = [R#{Name => maps:get(maps:get(Local, R), Index, Empty)} || R <- Rows],
                load_all(Store, Spec, Loaded, Rest)
            end;
        _ -> {error, invalid_query}
    end.

%% Bound the number of SQL parameters even when loading a large collection.
related(Store, Target, Key, Keys) ->
    batches(Store, Target, Key, Keys, length(Keys)).

batches(_, _, _, [], 0) -> {ok, []};
batches(Store, Target, Key, Keys, Count) ->
    N = min(Count, 500),
    {Batch, Rest} = lists:split(N, Keys),
    maybe
        {ok, Rows} ?= all(Store, Target, #{where => [{Key, in, Batch}]}),
        {ok, Tail} ?= batches(Store, Target, Key, Rest, Count - N),
        {ok, Rows ++ Tail}
    end.

%% The one lookup behind every public function. Model names are trusted
%% application data, so a missing one is a mistake in the program. Name it
%% alone: a failed map lookup would carry every declared schema.
-doc false.
schema({_, Schemas, _}, Model) ->
    case Schemas of
        #{Model := Spec} -> Spec;
        #{} -> error({unknown_model, Model})
    end.

execute(Store, Model, Op) ->
    zev_connection:call(Store, {execute, Model, Op}).

row(Model, #{revision := Rev} = Row) ->
    (maps:remove(revision, Row))#{'__meta__' => #{model => Model, revision => Rev}}.

%% The CLI runs offline with the same options as the application's pool.
%% Never print connection options, driver replies or application data.
-doc false.
maintenance(Action, #{models := Models, database := Database} = Options, Paths)
        when Action =:= backup; Action =:= restore ->
    Adapter = maps:get(adapter, Options, zev_sqlite),
    case Adapter of
        zev_sqlite ->
            {ok, _} = application:ensure_all_started(Adapter),
            Adapter:maintenance(Action, Database, zev_model:schemas(Models), Paths);
        _ -> fail("Use the database server's own backup and restore tools.")
    end;
maintenance(Action, #{models := Models, database := Database} = Options, _)
        when Action =:= status; Action =:= setup; Action =:= seed ->
    Adapter = maps:get(adapter, Options, zev_sqlite),
    Target = target(Action, Adapter, Database),
    {ok, _} = application:ensure_all_started(Adapter),
    case open(Adapter, Target, Models) of
        {ok, Store} ->
            try
                case plan(Store) of
                    {ok, []} when Action =:= seed -> seed(Store, maps:get(seed, Options, undefined));
                    {ok, []} -> io:put_chars("Schema is up to date.\n");
                    {ok, _} when Action =:= seed -> fail("Apply pending schema changes before seeding.");
                    {ok, Steps} ->
                        [io:format("  ~tp~n", [Step]) || Step <- Steps],
                        apply_plan(Action, Store);
                    {error, Reason} -> refused(Reason)
                end
            after close(Store) end;
        {error, Reason} -> refused(Reason)
    end.

seed(Store, Fun) when is_function(Fun, 1) ->
    case transaction(Store, Fun) of
        ok -> io:put_chars("Seed completed.\n");
        {ok, _} -> io:put_chars("Seed completed.\n");
        _ -> fail("Seed failed. Check the database before retrying.")
    end;
seed(_, _) ->
    fail("Set seed => fun Module:seed/1 in the options returned by database/0.").

target(Action, zev_sqlite, File) ->
    case unicode:characters_to_binary(File) of
        <<>> -> fail("Set a SQLite filename.");
        <<"file:", _/binary>> -> fail("Set a SQLite filename without a file: URI prefix.");
        ~":memory:" -> fail("Offline commands require a persistent SQLite file.");
        Path when Action =:= setup ->
            ok = filelib:ensure_dir(Path),
            Path;
        Path ->
            %% Opening a missing SQLite file would create it during preview.
            case file:read_file_info(Path) of
                {ok, _} -> Path;
                {error, enoent} -> ":memory:";
                {error, _} -> fail("Cannot inspect the SQLite file.")
            end
    end;
target(_, _, Options) -> Options.

apply_plan(status, _) ->
    io:put_chars("Pending changes. Run bin/zev db setup --offline to apply them.\n");
apply_plan(setup, Store) ->
    case migrate(Store) of
        ok -> io:put_chars("Schema is up to date.\n");
        {error, Reason} -> refused(Reason)
    end.

-spec refused(term()) -> no_return().
refused({removed_field, Table, Name}) ->
    fail(io_lib:format("Column ~p.~ts is missing from the model. Restore the field and plan how to move its data.", [Table, Name]));
refused({changed_field, Table, Name}) ->
    fail(io_lib:format("Column ~p.~ts changed. Check its type, default and constraints before migrating.", [Table, Name]));
refused({reserved_table, Table}) ->
    fail(io_lib:format("Table name ~p is reserved by the database.", [Table]));
refused({unsafe_addition, Table, Field}) ->
    fail(io_lib:format("Cannot add ~p.~p safely. Add a nullable field or supply a suitable default.", [Table, Field]));
refused({incompatible_schema, Table}) ->
    fail(io_lib:format("Incompatible change to ~p. Check for renamed, removed or changed fields and indexes.", [Table]));
refused({schema_drift, Table}) ->
    fail(io_lib:format("Table ~p differs from the migration journal. Check zev_inspect:drift/1.", [Table]));
refused({unmanaged_table, Table}) ->
    fail(io_lib:format("Existing table ~p is not managed by this store.", [Table]));
refused({removed_table, _}) ->
    fail("A previously managed table is missing from the model list.");
refused(busy) -> fail("Database busy. Stop other database users before retrying.");
refused(_) -> fail("Cannot verify the database. Check the connection and schema before retrying.").

fail(Message) -> throw({database_error, Message}).
