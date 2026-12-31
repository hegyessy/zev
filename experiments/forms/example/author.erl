-module(author).
-moduledoc false.
-behaviour(zev_model).
-export([schema/0, create/3, label/1, search/2, options/2]).

schema() ->
    #{table => authors, fields => #{
        name => #{type => text, required => true},
        description => #{type => text, required => true},
        search_text => #{type => text, required => true}
    }}.

%% Store a folded copy for literal substring search. Keep the original spelling.
-spec create(zev_store:store(), binary(), binary()) -> {ok, zev_model:row()} | {error, term()}.
create(Db, Name, Description) ->
    Author = #{name => Name, description => Description},
    zev_store:create(Db, author, Author#{search_text => fold(label(Author))}).

-spec label(null | #{name := binary(), description := binary(), atom() => term()}) -> binary().
label(null) -> ~"No author";
label(#{name := Name, description := Description}) ->
    <<Name/binary, " · "/utf8, Description/binary>>.

fold(Text) -> unicode:characters_to_nfc_binary(string:casefold(Text)).

-spec search(zev_store:readable(), binary()) -> {ok, zev_store:page()} | {error, term()}.
search(Db, Query) ->
    zev_store:page(Db, author, #{
        search => #{fields => [search_text], text => fold(string:trim(Query))},
        order_by => order(), limit => 4}).

order() -> [{name, asc}, {description, asc}].

%% A small initial list fits the ordinary form. Keep the current author
%% selectable even when they fall outside that list.
-spec options(zev_store:readable(), pos_integer() | null | invalid) ->
    {ok, [zev_model:row()]} | {error, term()}.
options(Db, Id) ->
    maybe
        {ok, First} ?= zev_store:all(Db, author, #{order_by => order(), limit => 3}),
        case is_integer(Id) andalso not lists:member(Id, [I || #{id := I} <- First]) of
            true -> include_current(Db, Id, First);
            false -> {ok, First}
        end
    end.

include_current(Db, Id, First) ->
    case zev_store:get(Db, author, Id) of
        {ok, Current} -> {ok, [Current | First]};
        not_found -> {ok, First};
        Error -> Error
    end.
