-module(database_schema_probe).
-export([prepare/0, upgrade/0, verify/0, unsafe/0]).

prepare() ->
    Options = teamdesk_db:options(),
    ok = zev_store:maintenance(setup, Options, #{}),
    Abort = fun(Store) -> ok = teamdesk_db:seed(Store), {error, abort} end,
    refused(seed, Options#{seed => Abort}),
    with_store(Options, fun(Store) ->
        {ok, []} = zev_store:all(Store, teamdesk_team),
        {ok, []} = zev_store:all(Store, teamdesk_member)
    end),
    ok = zev_store:maintenance(seed, Options#{seed => fun teamdesk_db:seed/1}, #{}),
    with_store(Options, fun(Store) ->
        {ok, [#{team := #{name := ~"Engineering"}, name := ~"Ada"} = Member]} =
            zev_store:all(Store, teamdesk_member, #{include => [team]}),
        ok = file:write_file("before.term", term_to_binary(Member))
    end).

upgrade() ->
    Options = teamdesk_db:options(),
    with_store(Options, fun(Store) ->
        {ok, [{add, members, nickname}]} = zev_store:plan(Store)
    end),
    Backup = #{backup => "backup #1 (100%)"},
    ok = zev_store:maintenance(backup, Options, Backup),
    ok = zev_store:maintenance(setup, Options, #{}),
    ok = zev_store:maintenance(restore, Options, Backup#{into => "recovered"}),
    Restored = Options#{database => "recovered/database.sqlite3"},
    with_store(Restored, fun(Store) ->
        {ok, [{add, members, nickname}]} = zev_store:plan(Store)
    end),
    ok = zev_store:maintenance(setup, Restored, #{}),
    ok = verify(Restored),
    %% A database can have healthy pages and still contain an orphaned member.
    {ok, Db} = zev_sqlite:open(maps:get(database, Restored)),
    try
        ok = esqlite3:exec(Db, "PRAGMA foreign_keys=OFF; DELETE FROM teams"),
        [[~"ok"]] = esqlite3:q(Db, "PRAGMA integrity_check")
    after zev_sqlite:close(Db) end,
    refused(backup, Restored, #{backup => "broken"}),
    false = filelib:is_dir("broken"),
    ok.

verify() -> verify(teamdesk_db:options()).
verify(Options) ->
    {ok, Bytes} = file:read_file("before.term"),
    Expected = (binary_to_term(Bytes))#{nickname => null},
    with_store(Options, fun(Store) ->
        {ok, []} = zev_store:plan(Store),
        {ok, [Expected]} = zev_store:all(Store, teamdesk_member, #{include => [team]})
    end).

unsafe() ->
    Options = teamdesk_db:options(),
    with_store(Options, fun(Store) ->
        {error, {unsafe_addition, members, shelf}} = zev_store:plan(Store)
    end),
    refused(setup, Options).

refused(Action, Options) -> refused(Action, Options, #{}).

refused(Action, Options, Paths) ->
    try zev_store:maintenance(Action, Options, Paths) of
        _ -> error({unexpected_success, Action})
    catch throw:{database_error, _} -> ok end.

with_store(#{database := File, models := Models}, Fun) ->
    {ok, _} = application:ensure_all_started(zev_sqlite),
    {ok, Store} = zev_store:open(File, Models),
    try Fun(Store), ok after zev_store:close(Store) end.
