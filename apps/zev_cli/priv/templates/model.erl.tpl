-module(@@MODEL@@).
-behaviour(zev_model).
-export([schema/0]).

schema() ->
    #{table => @@NAME@@, fields => #{
        @@SCHEMA@@}}.
