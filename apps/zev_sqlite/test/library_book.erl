-module(library_book).
-behaviour(zev_model).
-export([schema/0, validate/1]).

schema() ->
    #{table => books,
      fields => #{
          title => #{type => text, required => true},
          catalog_number => #{type => text, unique => true},
          published => date,
          available => #{type => boolean, required => true, default => true}
      },
      relationships => #{loans => {has_many, library_loan, book_id}}}.

validate(#{title := Title}) ->
    case string:trim(Title) of
        <<>> -> #{title => blank};
        _ -> #{}
    end.
