-module(zev_html_check_SUITE).
-export([suite/0, all/0, html/1]).
suite() -> [{timetrap, {minutes, 15}}].
all() -> [html].
html(_) -> zev_html_check:check(ct:get_config(root)).
