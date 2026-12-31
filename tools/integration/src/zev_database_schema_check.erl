%% Run the displayed models in fresh VMs so no old BEAM or connection survives.
-module(zev_database_schema_check).
-export([check/1]).

check(Root) ->
    zev_tool_files:temporary(fun(Work) ->
        Env = [{"ZEV_DATABASE", filename:join(Work, "members.sqlite3")}],
        Paths = filelib:wildcard(filename:join(Root, "_build/test/lib/*/ebin")),
        [Store] = [P || P <- Paths, filename:basename(filename:dirname(P)) =:= "zev_store"],
        ok = zev_tool_guide:copy_samples(Root, Work, [
            {"database_maintenance_module", "teamdesk_db.erl"},
            {"database_maintenance_team", "teamdesk_team.erl"},
            {"database_maintenance_member", "teamdesk_member.erl"}]),
        Compile = fun(Sources) ->
            zev_tool_distribution:run(["erlc", "-Werror", "-pa", Store | Sources], Work, Env, 30000)
        end,
        Probe = filename:join(Root, "scripts/fixtures/database_schema_probe.erl"),
        Compile(["teamdesk_db.erl", "teamdesk_team.erl", "teamdesk_member.erl", Probe]),
        Run = fun(Function) ->
            Code = "ok = database_schema_probe:" ++ Function ++ "(), halt().",
            zev_tool_distribution:run(["erl", "-noshell", "-pa", Work | Paths] ++
                ["-eval", Code], Work, Env, 30000)
        end,
        Run("prepare"),
        ok = zev_tool_guide:copy_samples(Root, Work, [
            {"database_schema_changes_schema", "teamdesk_member.erl"}]),
        Compile(["teamdesk_member.erl"]),
        Run("upgrade"),
        Run("verify"),
        ok = zev_tool_files:replace(filename:join(Work, "teamdesk_member.erl"),
            ~"nickname => text,", ~"nickname => text, shelf => #{type => integer, required => true},"),
        Compile(["teamdesk_member.erl"]),
        Run("unsafe"),
        ok = zev_tool_guide:copy_samples(Root, Work, [
            {"database_schema_changes_schema", "teamdesk_member.erl"}]),
        Compile(["teamdesk_member.erl"]),
        Run("verify"),
        ct:pal("Passed seed rollback, additive migration with unchanged records and revisions, "
            "pre-upgrade backup and recovery, unsafe change refusal and restart.")
    end).
