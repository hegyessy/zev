-module(ledger_owner).
-behaviour(zev_model).
-export([schema/0, models/0, scope/2, authorized/2]).

models() -> [ledger_owner, ledger_category, ledger_bank, ledger_entry, ledger_opening].

schema() ->
    #{table => owners,
      fields => #{main_cents => #{type => integer, required => true},
                  generation => #{type => integer, required => true, default => 1}},
      relationships => #{categories => {has_many, ledger_category, owner_id}}}.

%% Call in the report snapshot or the write transaction. All transfers
%% reserve this owner first, including transfers to different categories.
authorized(Store, {Id, Generation}) when is_integer(Id), Id > 0 ->
    case zev_store:get(Store, ?MODULE, Id) of
        {ok, #{generation := Generation}} -> {ok, scope(Store, Id)};
        {error, _} = Error -> Error;
        _ -> {error, unauthorized}
    end;
authorized(_, _) -> {error, unauthorized}.

scope(Tx, Id) ->
    zev_store:scope(Tx, #{M => #{owner_id => Id}
        || M <- [ledger_bank, ledger_category, ledger_entry]}).
