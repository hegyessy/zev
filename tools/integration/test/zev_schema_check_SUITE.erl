-module(zev_schema_check_SUITE).
-export([suite/0, all/0, schema/1]).

suite() -> [{timetrap, {minutes, 15}}].
all() -> [schema].
schema(_) ->
    Root = ct:get_config(root),
    Env = [{"REBAR_CACHE_DIR", filename:join(Root, ".rebar3")}],
    zev_tool_distribution:run(["rebar3", "as", "test", "compile"], Root, Env, 180000),
    zev_database_schema_check:check(Root).
