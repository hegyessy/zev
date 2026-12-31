-module(zev_optional_install_SUITE).
-export([suite/0, all/0, optional_install/1]).

suite() -> [{timetrap, {minutes, 30}}].
all() -> [optional_install].
optional_install(_) ->
    zev_optional_install:check(ct:get_config(root), ct:get_config(published, false), ct:get_config(command, undefined)).
