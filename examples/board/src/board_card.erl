-module(board_card).
-moduledoc false.
-behaviour(zev_model).
-export([schema/0]).

schema() ->
    #{table => board_cards,
      fields => #{version => #{type => integer, required => true},
                  position => #{type => text, required => true}}}.
