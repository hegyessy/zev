-module(zev_tailwind_check_SUITE).
-export([suite/0, all/0, tailwind/1]).
suite() -> [{timetrap, {minutes, 15}}].
all() -> [tailwind].
tailwind(_) -> zev_tailwind_check:check(ct:get_config(root)).
