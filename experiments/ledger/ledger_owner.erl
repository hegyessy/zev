-module(ledger_owner).
-behaviour(zev_model).
-export([schema/0, models/0, scope/2]).

models() -> [ledger_owner, ledger_category, ledger_bank, ledger_entry, ledger_opening].

schema() ->
    #{table => owners,
      fields => #{main_cents => #{type => integer, required => true},
                  generation => #{type => integer, required => true, default => 1}},
      relationships => #{categories => {has_many, ledger_category, owner_id}}}.

scope(Tx, Id) ->
    zev_store:scope(Tx, #{M => #{owner_id => Id}
        || M <- [ledger_bank, ledger_category, ledger_entry]}).
