%% Optional self-reference exercises both sides of the same table in a report.
-module(zev_shelf).
-behaviour(zev_model).
-export([schema/0]).

schema() ->
    #{table => shelves,
      fields => #{name => text, parent_id => #{type => integer, references => ?MODULE}},
      relationships => #{parent => {belongs_to, parent_id}}}.
