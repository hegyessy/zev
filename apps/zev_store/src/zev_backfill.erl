-module(zev_backfill).
-moduledoc """
Review a one-time data change before applying it. Include `zev_backfill`
in the store's model list and migrate the schema first. The history table
is an ordinary model. Read it with `zev_store:all(Store, zev_backfill)`.

Reserve each name for one change. Treat history as append-only. Keep the
plan in trusted application code and pause other writers while applying it.
The entire selection, its previews and the saved rows must fit in memory.
""".
-behaviour(zev_model).
-compile(warn_missing_doc).
-export([schema/0, plan/5, apply/2]).
-export_type([plan/0]).

-doc "The selection and its change previews in primary key order.".
-type plan() :: #{name := binary(), model := module(), where := zev_store:filters(),
                  changes := [zev_model:change()]}.

-doc false.
schema() ->
    #{table => zev_backfills, fields => #{
        name => #{type => text, required => true, unique => true},
        model => #{type => text, required => true},
        rows => #{type => integer, required => true},
        applied_at => #{type => timestamp, required => true}
    }}.

-doc """
Select rows and call the pure function once per row to obtain the patch.
Review each preview's `original`, `changes` and `errors`. Planning never
reserves a name or writes to the database.

    zev_backfill:plan(Store, ~"catalog_numbers", library_book,
        #{catalog_number => null}, fun(#{id := Id}) ->
            #{catalog_number => <<"LIB-", (integer_to_binary(Id))/binary>>}
        end).
""".
-spec plan(zev_store:readable(), binary(), module(), zev_store:filters(),
           fun((zev_model:row()) -> map())) -> {ok, plan()} | {error, term()}.
plan(Store, Name, Model, Where, Patch) ->
    maybe
        true ?= Name =/= <<>> andalso zev_model:valid(text, Name),
        {ok, []} ?= zev_store:all(Store, ?MODULE, #{where => #{name => Name}}),
        {ok, Rows} ?= zev_store:all(Store, Model, #{where => Where}),
        Changes = [zev_model:change(Row, Patch(Row)) || Row <- Rows],
        {ok, #{name => Name, model => Model, where => Where, changes => Changes}}
    else
        false -> {error, invalid_name};
        {ok, [_]} -> {error, already_applied};
        Error -> Error
    end.

-doc """
Apply a reviewed plan in a fresh transaction. Recheck the selection and
previews without calling the patch function again. Changes to the selected
rows or membership return `{error, stale_plan}`. A second application
returns `{error, already_applied}`. A row error from `zev_store:save_all/2`
rolls back the history entry too.

Every selected row receives a new revision, even for an empty patch.
An empty selection still records the name. Returns the saved history row,
including the selected count and the UTC time the operation started.
If the commit outcome is uncertain, reopen the store and check
the history by name before deciding what to do.
""".
-spec apply(zev_store:store(), plan()) -> {ok, zev_model:row()} | {error, term()}.
apply(Store, #{name := Name, model := Model, where := Where, changes := Changes}) ->
    zev_store:transaction(Store, fun(Tx) ->
        Entry = #{name => Name, model => atom_to_binary(Model),
                  rows => length(Changes), applied_at => calendar:universal_time()},
        maybe
            {ok, Saved} ?= reserve(Tx, Entry),
            {ok, Rows} ?= zev_store:all(Tx, Model, #{where => Where}),
            true ?= current(Rows, Changes),
            {ok, _} ?= zev_store:save_all(Tx, Changes),
            {ok, Saved}
        else
            false -> {error, stale_plan};
            Error -> Error
        end
    end).

%% Claim the unique name first. A competing runner must wait for this
%% transaction's outcome before it can proceed with the same name.
reserve(Tx, Entry) ->
    case zev_store:create(Tx, ?MODULE, Entry) of
        {error, unique} -> {error, already_applied};
        Result -> Result
    end.

current([], []) -> true;
current([Row | Rows], [#{submitted := Patch} = Change | Changes]) ->
    Change =:= zev_model:change(Row, Patch) andalso current(Rows, Changes);
current(_, _) -> false.
