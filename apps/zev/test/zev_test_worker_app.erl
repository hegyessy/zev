-module(zev_test_worker_app).
-behaviour(zev_app).
-export([routes/0, children/0]).
routes() -> [{get, <<"/">>, fun(_) ->
    true = is_pid(whereis(zev_test_worker)),
    zev_http:text(<<"worker ready">>)
end}].
children() -> [#{id => worker, start => {zev_test_worker, start_link, []}}].
