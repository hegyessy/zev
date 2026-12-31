-module(zev_live_check_SUITE).
-export([suite/0, all/0, live/1]).
suite() -> [{timetrap, {minutes, 15}}].
all() -> [live].
live(_) -> zev_live_check:check(ct:get_config(root)).
