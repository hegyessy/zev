-module(zev_reload_check_SUITE).
-export([suite/0, all/0, reload/1]).
suite() -> [{timetrap, {minutes, 15}}].
all() -> [reload].
reload(_) -> zev_reload_check:check(ct:get_config(root)).
