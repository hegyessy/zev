-module(library).
-export([models/0, book_form/2, catalog_numbers/1,
         checkout/4, checkout/5, checkin/3, extend_due_date/3,
         dashboard/2, overdue/1, overdue/2, overdue_for/2, overdue_by_member/2, loans/3,
         members_without_overdue/2, readers_in_common/2]).

models() -> [library_book, library_member, library_loan, library_receipt, zev_backfill].

book_form(Book, Params) ->
    zev_model_form:bind(Book, [title, published], Params).

catalog_numbers(Store) ->
    zev_backfill:plan(Store, ~"catalog_numbers", library_book,
        #{catalog_number => null}, fun(#{id := Id}) ->
            #{catalog_number => <<"LIB-", (integer_to_binary(Id))/binary>>}
        end).

checkout(Store, BookId, MemberId, Due) ->
    checkout(Store, BookId, MemberId, Due, calendar:universal_time()).

checkout(Store, BookId, MemberId, Due, IssuedAt) ->
    zev_store:transaction(Store, fun(Tx) ->
        maybe
            {ok, #{available := true} = Book} ?= zev_store:get(Tx, library_book, BookId),
            {ok, _} ?= zev_store:update(Tx, Book, #{available => false}),
            {ok, Loan} ?= zev_store:create(Tx, library_loan, #{
                book_id => BookId, member_id => MemberId, due => Due, issued_at => IssuedAt
            }),
            {ok, _} ?= library_receipt:queue(Tx, Loan),
            {ok, Loan}
        else
            {ok, #{available := false}} -> {error, already_borrowed};
            Other -> Other
        end
    end).

checkin(_, _, null) -> {error, return_date_required};
checkin(Store, LoanOrId, Date) ->
    zev_store:transaction(Store, fun(Tx) ->
        maybe
            {ok, #{returned := null, book_id := Id} = Loan} ?= loan(Tx, LoanOrId),
            {ok, _} ?= zev_store:update(Tx, Loan, #{returned => Date}),
            {ok, Book} ?= zev_store:get(Tx, library_book, Id),
            zev_store:update(Tx, Book, #{available => true})
        else
            {ok, #{returned := _}} -> {error, already_returned};
            Other -> Other
        end
    end).

%% A form keeps the original row so the update checks its revision.
loan(_, #{'__meta__' := #{model := library_loan}} = Loan) -> {ok, Loan};
loan(Tx, Id) -> zev_store:get(Tx, library_loan, Id).

extend_due_date(Store, Closed, Reopens) ->
    case valid_closure(Closed, Reopens) of
        true -> zev_store:transaction(Store, fun(Tx) -> extend(Tx, Closed, Reopens) end);
        false -> {error, invalid_closure}
    end.

valid_closure(Closed, Reopens) ->
    zev_model:valid(date, Closed) andalso
    zev_model:valid(date, Reopens) andalso
    Closed < Reopens.

extend(Tx, Closed, Reopens) ->
    Query = #{where => #{due => Closed, returned => null}},
    maybe
        {ok, Loans} ?= zev_store:all(Tx, library_loan, Query),
        Changes = [zev_model:change(Loan, #{due => Reopens}) || Loan <- Loans],
        {ok, Saved} ?= zev_store:save_all(Tx, Changes),
        {ok, length(Saved)}
    else
        {error, {change, _, Reason}} -> {error, Reason};
        Error -> Error
    end.

dashboard(Store, Today) ->
    zev_store:snapshot(Store, fun(View) ->
        maybe
            {ok, Loans} ?= overdue(View, Today),
            {ok, Borrowers} ?= overdue_by_member(View, Today),
            {ok, Clear} ?= members_without_overdue(View, Today),
            {ok, #{overdue => Loans, borrowers => Borrowers, clear => Clear}}
        end
    end).

overdue(Today) ->
    [{returned, eq, null}, {due, lt, Today}].

overdue_for(MemberId, Today) ->
    [{member_id, eq, MemberId} | overdue(Today)].

overdue(Store, Today) ->
    zev_store:all(Store, library_loan, report(overdue(Today))).

members_without_overdue(Store, Today) ->
    zev_store:all(Store, library_member, #{where => [{loans, none, overdue(Today)}]}).

overdue_by_member(Store, Today) ->
    zev_store:summarize(Store, library_loan, #{
        where => overdue(Today),
        group_by => member_id,
        select => #{name => {related, member, name}, books => count, oldest => {min, due}},
        order_by => [{books, desc}, {oldest, asc}]
    }).

readers_in_common(Tx, Minimum) ->
    case zev_model:valid(integer, Minimum) andalso Minimum > 0 of
        false -> {error, invalid_minimum};
        true -> book_pairs(Tx, Minimum)
    end.

book_pairs(Tx, Minimum) ->
    SQL = ~"""
        WITH borrowed AS (
            SELECT DISTINCT member_id, book_id FROM loans
        )
        SELECT a.book_id, b.book_id, count(*) AS readers
        FROM borrowed a JOIN borrowed b ON a.member_id = b.member_id
        WHERE a.book_id < b.book_id
        GROUP BY a.book_id, b.book_id
        HAVING count(*) >= $1
        """,
    maybe
        {ok, Rows} ?= zev_sql:select(Tx, SQL, [Minimum]),
        Ranked = lists:sort([{-N, A, B} || {A, B, N} <- Rows]),
        {ok, [#{books => {A, B}, readers => -Rank} || {Rank, A, B} <- Ranked]}
    end.

loans(Store, Where, Size) ->
    zev_store:page(Store, library_loan, (report(Where))#{limit => Size}).

report(Where) ->
    #{where => Where, order_by => [{due, asc}], include => [book, member]}.
