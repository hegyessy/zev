-module(ledger_category).
-behaviour(zev_model).
-export([schema/0]).

schema() ->
    #{table => categories,
      fields => #{owner_id => #{type => integer, required => true, references => ledger_owner},
                  cents => #{type => integer, required => true}}}.
