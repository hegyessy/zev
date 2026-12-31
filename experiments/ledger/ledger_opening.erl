-module(ledger_opening).
-behaviour(zev_model).
-export([schema/0, plan/1, apply/2]).

-define(NAME, ~"ledger.opening_balances.v1").

%% A separate application journal for changes spanning several models.
schema() ->
    #{table => ledger_migrations,
      fields => #{name => #{type => text, required => true, unique => true},
                  owners => #{type => integer, required => true},
                  applied_at => #{type => timestamp, required => true}}}.

plan(Db) ->
    zev_store:snapshot(Db, fun(View) ->
        case zev_store:all(View, ?MODULE, #{where => #{name => ?NAME}}) of
            {ok, []} -> preview(View);
            {ok, [_]} -> {error, already_applied};
            Error -> Error
        end
    end).

%% This upgrade starts with new, empty destination tables. An unmarked
%% partial import needs investigation before any more balances are posted.
preview(Db) ->
    maybe
        {ok, []} ?= zev_store:all(Db, ledger_bank, #{limit => 1}),
        {ok, []} ?= zev_store:all(Db, ledger_entry, #{limit => 1}),
        {ok, Owners} ?= zev_store:all(Db, ledger_owner, #{include => [categories]}),
        {ok, #{name => ?NAME, owners => [opening(O) || O <- Owners]}}
    else
        {ok, [_]} -> {error, existing_balances};
        Error -> Error
    end.

opening(#{main_cents := Available, categories := Categories} = Owner) ->
    Total = Available + lists:sum([N || #{cents := N} <- Categories]),
    #{owner => maps:remove(categories, Owner), bank_cents => Total, categories => Categories}.

apply(Db, #{name := ?NAME, owners := Owners} = Reviewed) ->
    zev_store:transaction(Db, fun(Tx) ->
        Marker = #{name => ?NAME, owners => length(Owners), applied_at => calendar:universal_time()},
        %% Only the name collision means "already applied". All later
        %% failures must escape the callback and roll back this insert too.
        case zev_store:create(Tx, ?MODULE, Marker) of
            {ok, Saved} ->
                maybe
                    {ok, Reviewed} ?= preview(Tx),
                    ok ?= post(Tx, Owners),
                    {ok, Saved}
                else
                    {ok, _} -> {error, stale_plan};
                    Error -> Error
                end;
            {error, unique} -> {error, already_applied};
            Error -> Error
        end
    end).

post(_, []) -> ok;
post(Tx, [#{owner := #{id := Id} = Owner, bank_cents := Total, categories := Cats} | Rest]) ->
    Owned = ledger_owner:scope(Tx, Id),
    maybe
        {ok, Bank} ?= zev_store:create(Owned, ledger_bank, #{cents => Total}),
        ok ?= entries(Owned, [Bank | Cats]),
        {ok, _} ?= zev_store:update(Tx, Owner, #{main_cents => 0}),
        post(Tx, Rest)
    end.

entries(_, []) -> ok;
entries(Owned, [#{cents := Cents} = Row | Rest]) ->
    maybe
        {ok, _} ?= ledger_entry:record(Owned, Row, ~"opening", Cents),
        entries(Owned, Rest)
    end.
