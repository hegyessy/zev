-module(zev_generators_SUITE).
-export([suite/0, all/0, generators/1]).

suite() -> [{timetrap, {minutes, 15}}].
all() -> [generators].
generators(_) -> zev_generators:check(ct:get_config(root)).
