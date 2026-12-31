-module(ledger_transfer).
-export([submit/3]).

%% Identity comes from the server session. The only client input is the
%% decoded submission, never attributes or a previous Live result.
submit(Db, Identity, Params) ->
    case ledger_form:transfer(Params) of
        #{errors := [], attributes := Transfer} ->
            zev_store:transaction(Db, fun(Tx) -> save(Tx, Identity, Transfer) end);
        Form -> {error, Form}
    end.

save(Tx, {Id, Generation}, Transfer) when is_integer(Id), Id > 0 ->
    case zev_store:get(Tx, ledger_owner, Id) of
        {ok, #{generation := Generation}} -> move(ledger_owner:scope(Tx, Id), Transfer);
        {error, _} = Error -> Error;
        _ -> {error, unauthorized}
    end;
save(_, _, _) -> {error, unauthorized}.

%% Allocating money changes the category and its history. The bank
%% already holds the full balance, including the allocated portion.
move(Owned, #{category_id := Id, cents := Cents, direction := Direction}) ->
    maybe
        {ok, Categories} ?= zev_store:all(Owned, ledger_category),
        {value, #{cents := Balance} = Category} ?=
            lists:search(fun(C) -> maps:get(id, C) =:= Id end, Categories),
        {ok, [_ | _] = Banks} ?= zev_store:all(Owned, ledger_bank),
        {ok, Delta} ?= delta(Direction, Cents, Balance, sum(Banks) - sum(Categories)),
        {ok, Updated} ?= zev_store:update(Owned, Category, #{cents => Balance + Delta}),
        ledger_entry:record(Owned, Updated, ~"transfer", Delta)
    else
        false -> {error, unknown_category};
        {ok, []} -> {error, missing_bank};
        Error -> Error
    end.

delta(~"to_category", Cents, _, Available) when Cents =< Available -> {ok, Cents};
delta(~"to_main", Cents, Balance, _) when Cents =< Balance -> {ok, -Cents};
delta(_, _, _, _) -> {error, insufficient_funds}.

sum(Rows) -> lists:sum([N || #{cents := N} <- Rows]).
