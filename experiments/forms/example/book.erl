-module(book).
-moduledoc false.
-behaviour(zev_model).
-export([schema/0, validate/1, form/1, check/1, author_id/1, save/4, revision/1]).

schema() ->
    #{table => books, fields => #{
        title => #{type => text, required => true},
        author_id => #{type => integer, references => author},
        published => date
    }, relationships => #{author => {belongs_to, author_id}}}.

validate(#{title := Title}) ->
    case {string:trim(Title), string:length(Title)} of
        {<<>>, _} -> #{title => blank};
        {_, N} when N > 120 -> #{title => too_long};
        _ -> #{}
    end.

-spec form(zev_model:row()) -> zev_model:change().
form(Book) -> bind(Book, #{}).

%% These fields can be checked without the original in this model.
-spec check(#{binary() => binary()}) -> zev_model:change().
check(Fields) -> bind(book, Fields).

bind(Source, Fields) -> zev_model_form:bind(Source, [title, author_id, published], Fields).

-spec author_id(zev_model:change()) -> pos_integer() | null | invalid.
author_id(#{errors := #{author_id := _}}) -> invalid;
author_id(#{submitted := #{author_id := Id}}) -> Id;
author_id(#{original := #{author_id := Id}}) -> Id;
author_id(_) -> null.

-spec revision(zev_model:row()) -> binary().
revision(#{'__meta__' := #{revision := R}}) -> R.

%% The first comparison covers the time spent editing. update/3 checks
%% the row again at the write, covering the race after get/3.
-spec save(zev_store:store(), pos_integer(), binary(), map()) ->
    {ok, zev_model:row()} | not_found | {error, term()}.
save(Store, Id, Expected, Changes) ->
    case zev_store:get(Store, book, Id) of
        {ok, #{'__meta__' := #{revision := Expected}} = Book} ->
            zev_store:update(Store, Book, Changes);
        {ok, _} -> {error, conflict};
        Other -> Other
    end.
