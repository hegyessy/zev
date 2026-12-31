%% A checkout receipt is a snapshot. A later extension cannot change what
%% the reader was told at checkout, even if delivery has to be retried.
-module(library_receipt).
-behaviour(zev_model).
-export([schema/0, validate_change/2, queue/2, deliver/3]).

schema() ->
    #{table => receipts,
      fields => #{
          loan_id => #{type => integer, required => true, unique => true},
          book_id => #{type => integer, required => true},
          member_id => #{type => integer, required => true},
          due => #{type => date, required => true},
          retry_at => timestamp
      }}.

validate_change(new, #{retry_at := null}) -> #{retry_at => required};
validate_change(new, _) -> #{};
validate_change(Original, Candidate) ->
    #{K => immutable || K := V <- Candidate, K =/= retry_at, maps:get(K, Original) =/= V}.

queue(Tx, #{id := Id, issued_at := At} = Loan) ->
    Receipt = maps:with([book_id, member_id, due], Loan),
    zev_store:create(Tx, ?MODULE, Receipt#{loan_id => Id, retry_at => At}).

%% Claim one receipt for a minute. Send outside the transaction. A worker
%% that loses its claim cannot acknowledge another worker's delivery.
-spec deliver(zev_store:store(), calendar:datetime(), fun((map()) -> ok | {error, term()})) ->
    idle | {ok, pos_integer()} | {error, term()}.
deliver(Store, Now, Send) ->
    maybe
        {ok, #{loan_id := Id} = Receipt} ?=
            zev_store:transaction(Store, fun(Tx) -> claim(Tx, Now) end),
        ok ?= Send(maps:with([loan_id, book_id, member_id, due], Receipt)),
        {ok, _} ?= zev_store:update(Store, Receipt, #{retry_at => null}),
        {ok, Id}
    end.

claim(Tx, Now) ->
    Query = #{where => [{retry_at, lte, Now}], order_by => [{retry_at, asc}], limit => 1},
    case zev_store:all(Tx, ?MODULE, Query) of
        {ok, []} -> idle;
        {ok, [Receipt]} ->
            Seconds = calendar:datetime_to_gregorian_seconds(Now),
            Retry = calendar:gregorian_seconds_to_datetime(Seconds + 60),
            zev_store:update(Tx, Receipt, #{retry_at => Retry});
        Error -> Error
    end.
