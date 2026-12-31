-module(ledger_entry).
-behaviour(zev_model).
-export([schema/0, record/4]).

schema() ->
    #{table => entries,
      fields => #{owner_id => #{type => integer, required => true, references => ledger_owner},
                  bank_id => #{type => integer, references => ledger_bank},
                  category_id => #{type => integer, references => ledger_category},
                  reason => #{type => text, required => true},
                  cents => #{type => integer, required => true}}}.

%% Take the target from a scoped read or insert, never from a submitted ID.
record(Owned, #{id := Id, '__meta__' := #{model := Model}}, Reason, Cents) ->
    Key = case Model of ledger_bank -> bank_id; ledger_category -> category_id end,
    zev_store:create(Owned, ledger_entry, #{Key => Id, reason => Reason, cents => Cents}).
