-module(zev_database_maintenance_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Base = zev_tool_guide:fixture(Root, Work, "Maintenance Test"),
    Env = zev_tool_release:environment([{"ZEV_DATABASE", false} | Base]),
    Cli = zev_tool_registry:source(Root, Env, "bin/zev"),
    run([Cli, "new", "teamdesk"], Work, Env),
    App = filename:join(Work, "teamdesk"),
    run([Cli, "add", "data"], App, Env),
    ok = config(Root, App),
    run([Cli, "build"], App, Env),
    contains(run([Cli, "db", "setup"], App, Env, 1), ~"--offline"),
    Src = filename:join(App, "src"),
    contains(run([Cli, "db", "status", "--offline"], Src, Env), ~"Pending changes"),
    false = filelib:is_dir(filename:join(App, "data")),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    Packages = zev_tool_distribution:packages(),
    zev_tool_distribution:closure(App, lists:usort(["teamdesk" |
        lists:append([maps:get(Name, Packages) || Name <- ["zev", "zev_cli", "zev_dev", "zev_sqlite"]])])),
    exercise(App, Cli, Src, Env, ["--offline"]),
    run([Cli, "release"], App, Env),
    Launcher = filename:join(App, "_build/prod/rel/teamdesk/bin/teamdesk"),
    ReleaseEnv = database(Env, filename:join(Work, "release data.sqlite3")),
    exercise(App, Cli, Work, ReleaseEnv, ["--release", Launcher, "--offline"]),
    true = filelib:is_file(filename:join(App, "data/development.sqlite3")),
    Lock = zev_tool_files:read(filename:join(App, "rebar.lock")),
    ct:pal("Passed development and release setup, refusal while the database is in use, "
        "repeatable seed, backup, restore, preserved edits, overwrite refusal and "
        "damaged backup rejection.")
end).

config(Root, App) ->
    ok = zev_tool_guide:copy_samples(Root, App, [
        {"database_maintenance_team", "src/teamdesk_team.erl"},
        {"database_maintenance_member", "src/teamdesk_member.erl"},
        {"database_maintenance_module", "src/teamdesk_db.erl"}]),
    File = filename:join(App, "src/teamdesk.erl"),
    ok = zev_tool_files:replace(File, ~"-export([routes/0, config/0]).",
        zev_tool_guide:sample(Root, "database_maintenance_exports")),
    zev_tool_files:write(File, [zev_tool_files:read(File), "\n",
        zev_tool_guide:sample(Root, "database_maintenance_callback")]).

exercise(App, Cli, Cwd, Env, Flags) ->
    Db = fun(Args, Expected) -> run([Cli, "db" | Args] ++ Flags, Cwd, Env, Expected) end,
    Backup = filename:join(Cwd, "before change"),
    Recovered = filename:join(Cwd, "verified copy"),
    in_use(App, Env, fun() ->
        contains(Db(["setup"], 1), ~"Database busy. Stop other database users before retrying.")
    end),
    Db(["setup"], 0),
    Db(["seed"], 0),
    probe(App, Env, "{ok, _} = zev_store:update(S, Member, #{name => <<\"Edited\">>})"),
    Db(["seed"], 0),
    contains(Db(["status"], 0), ~"Schema is up to date."),
    contains(Db(["backup", Backup], 0), ~"Verified SQLite copy"),
    contains(Db(["backup", Backup], 1), ~"already exists"),
    Db(["restore", Backup, "--into", Recovered], 0),
    Copy = database(Env, filename:join(Recovered, "database.sqlite3")),
    contains(run([Cli, "db", "status" | Flags], Cwd, Copy), ~"Schema is up to date."),
    contains(Db(["restore", Backup, "--into", Recovered], 1), ~"already exists"),
    probe(App, Copy, "#{name := <<\"Edited\">>} = Member"),
    ok = zev_tool_files:write(filename:join(Backup, "database.sqlite3"), ~"Damaged backup"),
    Other = filename:join(Cwd, "invalid copy"),
    Db(["restore", Backup, "--into", Other], 1),
    false = filelib:is_dir(Other),
    probe(App, Env, "#{name := <<\"Edited\">>} = Member").

%% Another program still holds the write lock while setup has tables to create.
in_use(App, Env, Check) ->
    Code = "#{database := File} = teamdesk_db:options(), ok = filelib:ensure_dir(File), "
        "{ok, Db} = esqlite3:open(File), ok = esqlite3:exec(Db, \"BEGIN IMMEDIATE\"), "
        "io:put_chars(\"locked\n\"), receive stop -> ok end.",
    Holder = zev_tool_process:start(
        ["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Code],
        #{cwd => App, env => Env}),
    try
        zev_tool_process:output(Holder, ~"locked", 60000),
        Check()
    after zev_tool_process:stop(Holder)
    end.

probe(App, Env, Expression) ->
    Code = "#{database := File, models := Models} = teamdesk_db:options(), "
        "{ok, _} = application:ensure_all_started(zev_sqlite), "
        "{ok, S} = zev_store:open(File, Models), "
        "{ok, [#{team := #{name := <<\"Engineering\">>}} = Member]} = "
        "zev_store:all(S, teamdesk_member, #{include => [team]}), "
        "{ok, [_]} = zev_store:all(S, teamdesk_team), " ++ Expression ++
        ", ok = zev_store:close(S), halt().",
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(App)] ++ ["-eval", Code], App, Env).

database(Env, File) -> lists:keystore("ZEV_DATABASE", 1, Env, {"ZEV_DATABASE", File}).
contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
run(Command, App, Env) -> run(Command, App, Env, 0).
run(Command, App, Env, Expected) ->
    ct:pal("Running ~tp in ~ts", [Command, App]),
    case zev_tool_process:run(Command, #{cwd => App, env => Env}, 180000) of
        {Expected, Output} -> ct:log("~ts", [Output]), Output;
        {Status, Output} -> error({command_failed, Command, Expected, Status, Output})
    end.
