-module(zev_assets_check_SUITE).
-export([suite/0, all/0, assets/1]).
suite() -> [{timetrap, {minutes, 15}}].
all() -> [assets].
assets(_) -> zev_assets_check:check(ct:get_config(root)).
