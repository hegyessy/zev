-module(zev_static_export_check_SUITE).
-export([suite/0, all/0, fieldnotes/1]).

suite() -> [{timetrap, {minutes, 15}}].
all() -> [fieldnotes].
fieldnotes(_) -> zev_static_export_check:check(ct:get_config(root)).
