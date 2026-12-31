-module(board_card).
-moduledoc false.
-behaviour(zev_model).
-export([schema/0]).

schema() ->
    #{table => cards,
      fields => #{title => #{type => text, required => true},
                  lane => #{type => text, required => true},
                  changed => #{type => integer, required => true}}}.
