-module(zev_installed_cli_SUITE).
-export([suite/0, all/0, installed_cli/1]).

suite() -> [{timetrap, {minutes, 10}}].
all() -> [installed_cli].
installed_cli(_) -> zev_installed_cli:check(ct:get_config(root), ct:get_config(command)).
