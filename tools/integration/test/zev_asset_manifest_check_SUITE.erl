-module(zev_asset_manifest_check_SUITE).
-export([suite/0, all/0, asset_manifest/1]).
suite() -> [{timetrap, {minutes, 10}}].
all() -> [asset_manifest].
asset_manifest(_) -> zev_asset_manifest_check:check(ct:get_config(root)).
