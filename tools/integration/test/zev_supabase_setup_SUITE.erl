-module(zev_supabase_setup_SUITE).
-export([suite/0, all/0, setup/1]).
suite() -> [{timetrap, {minutes, 15}}].
all() -> [setup].
setup(_) -> zev_supabase_setup_check:check(ct:get_config(root)).
