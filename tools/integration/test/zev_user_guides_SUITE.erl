-module(zev_user_guides_SUITE).
-export([suite/0, all/0, user_guides/1]).

suite() -> [{timetrap, {minutes, 30}}].
all() -> [user_guides].
user_guides(_) -> zev_user_guides:check(ct:get_config(root)).
