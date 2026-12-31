-module(zev_inspect).
-moduledoc """
Inspect the work an application asks a store to do. Tracing runs the
application once in the calling process. Use a disposable store for
experiments that write data.
""".
-compile(warn_missing_doc).
-export([drift/1, trace/2, trace/3, observe/3]).
-export_type([difference/0, trace/0, statement/0, repeated/0]).

-doc """
A difference from the last migration. Database names stay binaries.
A known index uses the model declaration. A changed definition keeps its
name but differs in the catalog. A rename can appear as missing and extra.
""".
-type difference() :: missing_table | table_definition | column_order | constraints
                    | triggers | indexes | row_security
                    | {missing_column | extra_column | changed_column, binary()}
                    | {missing_index | extra_index | changed_index, zev_model:index() | binary()}.

-doc """
Compare the installed tables in this store with the last successful
migration. Return only tables with differences. No rows or SQL text
are returned. Use an idle store. The check makes no database changes.

    {ok, Changes} = zev_inspect:drift(Store),
    maps:get(loans, Changes, []).

Only tables in both the store's model list and the journal participate.
Unrecognized definitions can yield `table_definition` or `indexes`.
A new model field or index awaiting migration is absent from this report.
Use `zev_store:plan/1` to check the current models and pending changes.
An empty report alone does not establish that the store is ready.
An adapter without a schema journal can return `{error, unsupported}`.
""".
-spec drift(zev_store:store()) -> {ok, #{atom() => [difference()]}} | {error, term()}.
drift(Store) -> zev_connection:call(Store, drift).

-define(MAX_WIDTH, 64).
-define(MAX_ENTRIES, 100).
-record(trace, {sql = false, count = 0, entries = [], reads = #{}, ungrouped = 0}).

-doc """
One logical data request. Successful requests include a row count.
A page can fetch an extra row to check for a next page. A write counts
rows before any enclosing transaction commits or rolls back.
With SQL inspection enabled, a model read can include the statement
with placeholders, or `too_large` if it exceeds 4096 bytes.
""".
-type statement() :: #{operation := select | summary | insert | update | delete | save_all | select_sql,
                       model => module(), mode := standalone | transaction | snapshot,
                       duration_us := non_neg_integer(), status := ok | error,
                       rows => non_neg_integer(), sql => binary() | too_large}.

-doc "A comparison without its value, a related-row test, or a page continuation (`seek`).".
-type filter() :: {atom(), eq | ne | gt | gte | lt | lte | in | is_null | not_null}
                | {related, any | none, atom(), atom(), atom(), [filter()]} | {search, [atom()]} | seek.

-doc """
A repeated model read. `first` is its first request number, starting at 1.
`calls` includes the first call and failures. `rows` sums successful row
counts. `duration_us` sums the time spent waiting for all these calls.
Ties in call count are listed in order of first appearance.

The query description keeps field names, comparison operators and order.
It distinguishes null tests, page continuations and the presence of a
limit. Different bound values, page sizes and `in` list lengths can share
a description. Summaries also include the group key and selected expressions.
""".
-type repeated() :: #{model := module(), operation := select | summary,
                      mode := standalone | transaction | snapshot,
                      where := [filter()], order_by := [{atom(), asc | desc}],
                      limited := boolean(), group_by => atom(), select => map(), parent_where => [filter()],
                      first := pos_integer(), calls := pos_integer(), errors := non_neg_integer(),
                      rows := non_neg_integer(), duration_us := non_neg_integer()}.

-doc "Elapsed callback time, total requests, the first 100 in order and repeated model reads.".
-type trace() :: #{duration_us := non_neg_integer(), queries := non_neg_integer(),
                   statements := [statement()], omitted := non_neg_integer(),
                   repeated := [repeated()], ungrouped_reads := non_neg_integer()}.

-doc """
Run `Fun(Store)` and return its result together with a trace.

    {Result, Trace} = zev_inspect:trace(Store, fun(S) ->
        library:dashboard(S, Today)
    end).

Only this process's calls to this store count. This includes existing
handles for the same store and nested traces. Exceptions propagate.
Trace the whole call to `zev_store:transaction/2` from outside. If tracing
inside a transaction, return the application result to the transaction.
Returning the pair instead can change the commit decision.

Count model and native SQL requests sent to the store, including failed
requests. A batch counts once. Local validation failures, schema checks
and transaction control do not count. Times include waiting for replies.
`repeated` lists model reads by descending call count, including requests
past the first 100. Repetition can be intentional, as with paged reads.
Track the first 32 distinct descriptions with up to 64 predicates, sort
keys and output columns combined. `ungrouped_reads` counts model reads
outside those bounds. Writes and native SQL contribute only to the
request count and individual statements.

The trace omits SQL, parameters, row values and error details. The result
is the original application value and may contain private data.
""".
-spec trace(S, fun((S) -> T)) -> {T, trace()} when S :: zev_store:readable().
trace(Store, Fun) ->
    trace(Store, #{sql => false}, Fun).

-doc """
Trace as in `trace/2`, optionally including generated SQL for model reads.

    {Result, #{statements := Calls}} =
        zev_inspect:trace(Store, #{sql => true}, fun(S) ->
            library:dashboard(S, Today)
        end),
    [SQL || #{sql := SQL} <- Calls].

SQLite and PostgreSQL record the statement with placeholders, including
adapter-specific clauses. This can reveal schema names and the number of
placeholders. Bound values, native SQL, generated write SQL and plans stay
out of the trace. Statements over 4096 bytes appear as `too_large`.
A request rejected before it reaches the adapter has no SQL. Each nested
trace chooses independently whether to include SQL.
""".
-spec trace(S, #{sql := boolean()}, fun((S) -> T)) -> {T, trace()} when S :: zev_store:readable().
trace({Pid, _, _} = Store, #{sql := SQL} = Options, Fun)
        when is_boolean(SQL), map_size(Options) =:= 1 ->
    Key = trace_key(Pid),
    put(Key, [#trace{sql = SQL} | active(Key)]),
    try
        {Time, Result} = timer:tc(Fun, [Store]),
        [Trace | _] = get(Key),
        {Result, report(Trace, Time)}
    after
        case erase(Key) of
            [_ | Outer] when Outer =/= [] -> put(Key, Outer);
            _ -> ok
        end
    end.

report(#trace{count = N, entries = Rev, reads = Reads, ungrouped = Skipped}, Time) ->
    Ranked = [{-Calls, First, maps:merge(Query, Stats)} ||
        Query := #{calls := Calls, first := First} = Stats <- Reads, Calls > 1],
    #{duration_us => Time, queries => N, statements => lists:reverse(Rev),
      omitted => N - length(Rev), ungrouped_reads => Skipped,
      repeated => [Read || {_, _, Read} <- lists:sort(Ranked)]}.

%% The caller owns the collectors. No observer, lease or state survives
%% on the connection, even if a traced process is killed.
trace_key({scoped, Connection}) -> trace_key(Connection);
trace_key(Connection) -> {?MODULE, Connection}.

active(Key) ->
    case get(Key) of
        undefined -> [];
        Stack -> Stack
    end.

-doc false.
observe({Pid, _, Lease}, Request, Run) ->
    Key = trace_key(Pid),
    case {active(Key), Request} of
        {[], _} -> Run(Request);
        {Stack, {execute, Model, Op}} ->
            Kind = element(1, Op),
            Call = case capture_sql(Kind, Stack) of
                true -> {execute, Model, {inspect, Op}};
                false -> Request
            end,
            Info = #{model => Model, operation => Kind},
            record(Key, Stack, Lease, Info, Op, timer:tc(Run, [Call]));
        {Stack, {select_sql, _, _}} ->
            record(Key, Stack, Lease, #{operation => select_sql}, native, timer:tc(Run, [Request]));
        _ -> Run(Request)
    end.

capture_sql(Kind, Stack) when Kind =:= select; Kind =:= summary ->
    lists:any(fun(#trace{sql = SQL, count = N}) -> SQL andalso N < ?MAX_ENTRIES end, Stack);
capture_sql(_, _) -> false.

record(Key, Stack, Lease, Info, Op, {Time, Reply}) ->
    {Result, SQL} = case Reply of
        {inspected, R, Text} -> {R, Text};
        _ -> {Reply, undefined}
    end,
    Mode = case Lease of none -> standalone; {Kind, _} -> Kind end,
    Request = Info#{mode => Mode},
    Entry = outcome(Result, Request#{duration_us => Time}),
    Query = describe(Request, Op),
    put(Key, [append(Entry, Query, SQL, Trace) || Trace <- Stack]),
    Result.

outcome({ok, Rows}, Info) when is_list(Rows) -> Info#{status => ok, rows => length(Rows)};
outcome({ok, _}, Info) -> Info#{status => ok, rows => 1};
outcome({error, _}, Info) -> Info#{status => error}.

append(Entry, Query, SQL, #trace{sql = Show, count = N, entries = Rev} = Trace) ->
    Entries = if
        N >= ?MAX_ENTRIES -> Rev;
        Show, SQL =/= undefined -> [Entry#{sql => SQL} | Rev];
        true -> [Entry | Rev]
    end,
    group(Query, Entry, Trace#trace{count = N + 1, entries = Entries}).

group(other, _, Trace) -> Trace;
group(Query, Entry, #trace{count = N, reads = Reads, ungrouped = Skipped} = Trace) ->
    case Reads of
        #{Query := Stats} ->
            Trace#trace{reads = Reads#{Query := add(Entry, Stats)}};
        _ when is_map(Query), map_size(Reads) < 32 ->
            Initial = #{first => N, calls => 0, rows => 0, errors => 0, duration_us => 0},
            Trace#trace{reads = Reads#{Query => add(Entry, Initial)}};
        _ -> Trace#trace{ungrouped = Skipped + 1}
    end.

add(#{duration_us := Time, status := Status} = Entry,
    #{calls := Calls, rows := Rows, errors := Errors, duration_us := Total} = Stats) ->
    Failures = case Status of ok -> Errors; error -> Errors + 1 end,
    Stats#{calls := Calls + 1, rows := Rows + maps:get(rows, Entry, 0),
           errors := Failures, duration_us := Total + Time}.

%% Build a value-free key before retaining anything. Never truncate a
%% query to fit the budget: distinct reads could then look identical.
describe(Info, {select, Where, Order, Limit}) ->
    describe(Info, Where, Order, Limit, ?MAX_WIDTH);
describe(Info, {summary, Where, Columns, Order, Limit}) ->
    describe(Info, {summary, Where, Columns, Order, Limit, []});
describe(Info, {summary, Where, [{Group, _, group} | Columns], Order, Limit, Parent})
        when length(Columns) < ?MAX_WIDTH ->
    Select = #{K => Expr || {K, _, Expr} <- Columns},
    Budget = ?MAX_WIDTH - 1 - length(Columns),
    Summary = Info#{group_by => Group, select => Select},
    try lists:mapfoldl(fun predicate/2, Budget, Parent) of
        {[], _} -> describe(Summary, Where, Order, Limit, Budget);
        {Filters, Left} -> describe(Summary#{parent_where => Filters}, Where, Order, Limit, Left)
    catch throw:too_wide -> too_wide
    end;
describe(_, {summary, _, _, _, _, _}) -> too_wide;
describe(_, _) -> other.

describe(Info, Where, Order, Limit, Budget) when length(Order) =< Budget ->
    try lists:mapfoldl(fun predicate/2, Budget - length(Order), Where) of
        {Filters, _} -> Info#{where => Filters, order_by => Order, limited => Limit =/= infinity}
    catch throw:too_wide -> too_wide
    end;
describe(_, _, _, _, _) -> too_wide.

predicate(_, 0) -> throw(too_wide);
predicate({related, Mode, Local, Table, Remote, Inner}, N) ->
    {Filters, Left} = lists:mapfoldl(fun predicate/2, N - 1, Inner),
    {{related, Mode, Local, Table, Remote, Filters}, Left};
predicate({search, Keys, _}, N) when is_list(Keys) ->
    case length(Keys) =< N of
        true -> {{search, Keys}, N - length(Keys)};
        false -> throw(too_wide)
    end;
predicate({seek, Order, _}, N) when is_list(Order) -> {seek, N - 1};
predicate({K, eq, null}, N) -> {{K, is_null}, N - 1};
predicate({K, ne, null}, N) -> {{K, not_null}, N - 1};
predicate({K, Op, _}, N) -> {{K, Op}, N - 1}.
