-module(zev_skills_SUITE).
-export([suite/0, all/0, skills/1]).

suite() -> [{timetrap, {minutes, 15}}].
all() -> [skills].
skills(_) -> zev_skills_check:check(ct:get_config(root)).
