-module(zev_auth_check_SUITE).
-export([suite/0, all/0, auth/1]).

suite() -> [{timetrap, {minutes, 20}}].
all() -> [auth].
auth(_) -> zev_auth_check:check(ct:get_config(root)).
