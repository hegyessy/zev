-module(zev_maintenance_check_SUITE).
-export([suite/0, all/0, maintenance/1]).

suite() -> [{timetrap, {minutes, 15}}].
all() -> [maintenance].
maintenance(_) -> zev_database_maintenance_check:check(ct:get_config(root)).
