-module(zev_content_check_SUITE).
-export([suite/0, all/0, content/1, blog/1]).

suite() -> [{timetrap, {minutes, 30}}].
all() -> [content, blog].
content(_) -> zev_content_check:check(ct:get_config(root)).
blog(_) -> zev_content_check:blog(ct:get_config(root)).
