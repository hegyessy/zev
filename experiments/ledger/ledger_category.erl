-module(ledger_category).
-behaviour(zev_model).
-export([schema/0, history/3]).

schema() ->
    #{table => categories,
      fields => #{owner_id => #{type => integer, required => true, references => ledger_owner},
                  cents => #{type => integer, required => true}},
      relationships => #{entries => {has_many, ledger_entry, category_id}}}.

history(Db, Identity, Id) when is_integer(Id), Id > 0 ->
    zev_store:snapshot(Db, fun(View) ->
        maybe
            {ok, Owned} ?= ledger_owner:authorized(View, Identity),
            {ok, [Category]} ?= zev_store:all(Owned, ?MODULE,
                #{where => #{id => Id}, include => [entries]}),
            {ok, Category}
        else
            {ok, []} -> not_found;
            Error -> Error
        end
    end);
history(_, _, _) -> not_found.
