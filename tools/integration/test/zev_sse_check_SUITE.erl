-module(zev_sse_check_SUITE).
-export([suite/0, all/0, sse/1]).
suite() -> [{timetrap, {minutes, 30}}].
all() -> [sse].
sse(_) -> zev_sse_check:check(ct:get_config(root)).
