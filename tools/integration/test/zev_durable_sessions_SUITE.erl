-module(zev_durable_sessions_SUITE).
-export([suite/0, all/0, durable_sessions/1]).

suite() -> [{timetrap, {minutes, 30}}].
all() -> [durable_sessions].
durable_sessions(_) -> zev_durable_sessions:check(ct:get_config(root), #{
    published => ct:get_config(published, false), browsers => ct:get_config(browsers, []),
    screenshots => ct:get_config(screenshots, undefined)}).
