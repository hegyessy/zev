-module(@@APP@@_db).
-export([models/0, options/0, assign/2]).

models() -> [@@MODEL@@].

options() ->
    #{models => models(), database => os:getenv("ZEV_DATABASE", "data/development.sqlite3")}.

assign(Ctx, Next) ->
    case zev_pool:run(@@APP@@_db, fun(Store) -> Next(Ctx#{store => Store}) end) of
        {error, _} -> zev_http:text(503, ~"Storage unavailable. Check the latest record before retrying.");
        Response -> Response
    end.
