-module(zev_markdown_check_SUITE).
-export([suite/0, all/0, markdown/1]).

suite() -> [{timetrap, {minutes, 30}}].
all() -> [markdown].
markdown(_) -> zev_markdown_check:check(ct:get_config(root)).
