-module(ledger_transfer).
-export([preview/3, submit/3]).
-ifdef(TEST).
-export([move/2]).
-endif.

%% Both paths accept the original fields. A preview never becomes a command.
preview(Db, Identity, Params) ->
    transfer(Db, Identity, Params, preview).

submit(Db, Identity, Params) ->
    transfer(Db, Identity, Params, submit).

transfer(Db, Identity, Params, Mode) ->
    case ledger_form:transfer(Params) of
        #{errors := [], attributes := Transfer} ->
            Run = fun(Store) ->
                maybe
                    {ok, Owned} ?= ledger_owner:authorized(Store, Identity),
                    {ok, Change} ?= prepare(Owned, Transfer),
                    case Mode of
                        preview -> {ok, maps:without([category], Change)};
                        submit -> move(Owned, Change)
                    end
                end
            end,
            case Mode of
                preview -> zev_store:snapshot(Db, Run);
                submit -> zev_store:transaction(Db, Run)
            end;
        Form -> {error, Form}
    end.

move(Owned, #{category := Category, cents := New, delta := Delta}) ->
    maybe
        {ok, Updated} ?= zev_store:update(Owned, Category, #{cents => New}),
        ledger_entry:record(Owned, Updated, ~"transfer", Delta)
    end.

%% Allocating money changes the category and its history. The bank
%% already holds the full balance, including the allocated portion.
prepare(Owned, #{category_id := Id, cents := Cents, direction := Direction}) ->
    maybe
        {ok, Categories} ?= zev_store:all(Owned, ledger_category),
        {value, #{cents := Balance} = Category} ?=
            lists:search(fun(C) -> maps:get(id, C) =:= Id end, Categories),
        {ok, [_ | _] = Banks} ?= zev_store:all(Owned, ledger_bank),
        {ok, Delta} ?= delta(Direction, Cents, Balance, sum(Banks) - sum(Categories)),
        {ok, #{category => Category, category_id => Id, cents => Balance + Delta, delta => Delta}}
    else
        false -> {error, unknown_category};
        {ok, []} -> {error, missing_bank};
        Error -> Error
    end.

delta(~"to_category", Cents, _, Available) when Cents =< Available -> {ok, Cents};
delta(~"to_main", Cents, Balance, _) when Cents =< Balance -> {ok, -Cents};
delta(_, _, _, _) -> {error, insufficient_funds}.

sum(Rows) -> lists:sum([N || #{cents := N} <- Rows]).
