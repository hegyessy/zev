-module(zev_docs_cli_SUITE).
-export([suite/0, all/0, docs_cli/1]).

suite() -> [{timetrap, {minutes, 5}}].
all() -> [docs_cli].
docs_cli(_) -> zev_docs_cli:check(ct:get_config(root), ct:get_config(command)).
