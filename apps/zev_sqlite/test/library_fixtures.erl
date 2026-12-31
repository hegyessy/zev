-module(library_fixtures).
-export([namesakes/1, ledger/1]).

%% Two people share a name. Both have overdue books on the same day.
namesakes(S) ->
    Today = {2026,12,21},
    First = member(S, ~"Ada Lee"),
    Second = member(S, ~"Ada Lee"),
    lend(S, First, ~"Dune", ~"D1", {2026,12,16}),
    lend(S, First, ~"Emma", ~"E1", {2026,12,18}),
    lend(S, Second, ~"Dune", ~"D2", {2026,12,19}),
    lend(S, Second, ~"Rebecca", ~"R1", Today),
    Returned = lend(S, Second, ~"Persuasion", ~"P1", {2026,12,15}),
    {ok, _} = library:checkin(S, Returned, {2026,12,14}),
    #{today => Today, first => First, second => Second}.

member(S, Name) ->
    {ok, #{id := Id}} = zev_store:create(S, library_member, #{name => Name}),
    Id.

lend(S, Member, Title, Number, Due) ->
    {ok, #{id := Book}} = zev_store:create(S, library_book,
        #{title => Title, catalog_number => Number}),
    {ok, Loan} = library:checkout(S, Book, Member, Due, {{2026,12,1},{9,0,0}}),
    Loan.

%% Read every loan independently of the overdue report.
ledger(S) ->
    {ok, Loans} = zev_store:all(S, library_loan, #{include => [book]}),
    [{Member, Number, Due, Returned} ||
        #{member_id := Member, book := #{catalog_number := Number},
          due := Due, returned := Returned} <:- Loans].
