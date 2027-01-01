-module(zev_db_tests).
-include_lib("eunit/include/eunit.hrl").
-export([database/0, maintenance/3]).

database() -> {?MODULE, #{}}.
maintenance(migrate, #{}, #{}) -> ok;
maintenance(fail, #{}, #{}) -> error(private_value).

maintenance_test() ->
    ?assertEqual(0, zev_db:run(?MODULE, migrate, #{})),
    ?assertEqual(1, zev_db:run(?MODULE, fail, #{})),
    ?assertEqual(1, zev_db:run(zev_test_hello_app, migrate, #{})).
