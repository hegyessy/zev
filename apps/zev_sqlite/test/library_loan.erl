-module(library_loan).
-behaviour(zev_model).
-export([schema/0, validate/1, validate_change/2]).

schema() ->
    #{table => loans,
      fields => #{
          book_id => #{type => integer, references => library_book, required => true},
          member_id => #{type => integer, references => library_member, required => true},
          issued_at => timestamp,
          due => #{type => date, required => true},
          returned => date
      },
      indexes => [
          #{on => [due, id], where => #{returned => null}},
          #{on => [member_id, due], where => #{returned => null}}
      ],
      relationships => #{
          book => {belongs_to, book_id},
          member => {belongs_to, member_id}
      }}.

validate(#{issued_at := {Day, _}, returned := Date}) when Date =/= null, Date < Day ->
    #{returned => before_checkout};
validate(_) ->
    #{}.

%% Older loans have no known issue time. Require it only on new loans.
validate_change(new, #{issued_at := null}) ->
    #{issued_at => required};
validate_change(#{} = Original, #{issued_at := At}) ->
    case maps:get(issued_at, Original, null) of
        At -> #{};
        _ -> #{issued_at => immutable}
    end;
validate_change(_, _) ->
    #{}.
