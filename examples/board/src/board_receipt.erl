-module(board_receipt).
-moduledoc false.
-behaviour(zev_model).
-export([schema/0]).

schema() ->
    #{table => board_moves,
      fields => #{operation => #{type => text, required => true, unique => true},
                  expected => #{type => integer, required => true},
                  position => #{type => text, required => true}}}.
