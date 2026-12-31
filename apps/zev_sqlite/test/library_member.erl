-module(library_member).
-behaviour(zev_model).
-export([schema/0]).

schema() ->
    #{table => members,
      fields => #{name => #{type => text, required => true}},
      relationships => #{loans => {has_many, library_loan, member_id}}}.
