%% `zev db backup` and `zev db restore` copy an offline SQLite file into a
%% new folder. These tests call the same entry point as the command line.
-module(zev_sqlite_backup_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

-define(BUSY, "Database busy. Stop other database users before retrying.").
-define(FAILED_CHECKS,
        "SQLite integrity, references or schema checks failed. Use the matching application version.").

%% A private folder holding a migrated library with one member.
with_library(Test) ->
    Folder = filename:join(os:getenv("TMPDIR", "/tmp"),
                           binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(12)))),
    ok = file:make_dir(Folder),
    File = filename:join(Folder, "library.sqlite3"),
    try
        {ok, S} = zev_store:open(File, library:models()),
        ok = zev_store:migrate(S),
        {ok, Ada} = zev_store:create(S, library_member, #{name => ~"Ada"}),
        ok = zev_store:close(S),
        Test(Folder, #{models => library:models(), database => File}, Ada)
    after file:del_dir_r(Folder)
    end.

backup(Options, Folder) -> zev_store:maintenance(backup, Options, #{backup => Folder}).

members(File) ->
    {ok, S} = zev_store:open(File, library:models()),
    try
        ?assertEqual({ok, []}, zev_store:plan(S)),
        zev_store:all(S, library_member)
    after zev_store:close(S)
    end.

backup_and_restore_test() ->
    with_library(fun(Folder, Options, Ada) ->
        Backup = filename:join(Folder, "before-change"),
        ?assertEqual(ok, backup(Options, Backup)),
        %% Only the verified copy remains, in a folder private to its owner.
        ?assertEqual({ok, ["database.sqlite3"]}, file:list_dir(Backup)),
        {ok, #file_info{mode = Mode}} = file:read_file_info(Backup),
        ?assertEqual(8#700, Mode band 8#777),
        ?assertEqual({ok, [Ada]}, members(filename:join(Backup, "database.sqlite3"))),

        Recovered = filename:join(Folder, "recovery-check"),
        ?assertEqual(ok, zev_store:maintenance(restore, Options,
                                               #{backup => Backup, into => Recovered})),
        ?assertEqual({ok, [Ada]}, members(filename:join(Recovered, "database.sqlite3"))),

        %% Neither command writes into a folder that already exists.
        ?assertThrow({database_error, "Destination already exists. Choose a new directory."},
                     backup(Options, Backup)),
        ?assertEqual({ok, ["database.sqlite3"]}, file:list_dir(Backup))
    end).

%% The application was left running and holds the database. The operator
%% must hear that, not that the file is damaged or the release is wrong.
busy_source_test_() ->
    {timeout, 30, fun() -> with_library(fun(Folder, #{database := File} = Options, Ada) ->
        Backup = filename:join(Folder, "before-change"),
        {ok, App} = esqlite3:open(File),
        try
            ok = esqlite3:exec(App, "BEGIN EXCLUSIVE"),
            ?assertThrow({database_error, ?BUSY}, backup(Options, Backup)),
            %% The same words as the other offline commands, and no folder.
            ?assertThrow({database_error, ?BUSY}, zev_store:maintenance(status, Options, #{})),
            ?assertEqual({error, enoent}, file:list_dir(Backup)),
            ok = esqlite3:exec(App, "ROLLBACK")
        after esqlite3:close(App)
        end,
        ?assertEqual(ok, backup(Options, Backup)),
        ?assertEqual({ok, [Ada]}, members(filename:join(Backup, "database.sqlite3")))
    end) end}.

%% A readable SQLite file that this application never set up.
failed_checks_test() ->
    with_library(fun(Folder, Options, _) ->
        Other = filename:join(Folder, "notes.sqlite3"),
        {ok, Db} = esqlite3:open(Other),
        ok = esqlite3:exec(Db, "CREATE TABLE notes (body TEXT)"),
        ok = esqlite3:close(Db),
        Backup = filename:join(Folder, "before-change"),
        ?assertThrow({database_error, ?FAILED_CHECKS}, backup(Options#{database := Other}, Backup)),
        ?assertThrow({database_error, "Cannot open the SQLite source for reading."},
                     backup(Options#{database := filename:join(Folder, "missing.sqlite3")}, Backup)),
        ?assertEqual({error, enoent}, file:list_dir(Backup))
    end).
