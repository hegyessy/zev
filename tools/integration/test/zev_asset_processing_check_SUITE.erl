-module(zev_asset_processing_check_SUITE).
-export([suite/0, all/0, asset_processing/1]).
suite() -> [{timetrap, {minutes, 15}}].
all() -> [asset_processing].
asset_processing(_) -> zev_asset_processing_check:check(ct:get_config(root)).
