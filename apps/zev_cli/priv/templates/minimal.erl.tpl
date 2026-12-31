-module(@@APP@@).
-behaviour(zev_app).
-export([routes/0, config/0]).

routes() ->
    [
        zev:get(~"/", ~"home", #{title => ~"Welcome to @@APP@@"})
    ].

config() ->
    #{views => #{layout => ~"layouts/site"}, error_handler => #{404 => ~"404"}}.
