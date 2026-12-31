%% Backup and restore both copy an offline database into a fresh directory.
-module(zev_sqlite_backup).
-moduledoc false.
-compile(warn_missing_doc).
-export([copy/3]).

-doc false.
copy(Source, Directory, Schemas) ->
    Partial = filename:join(Directory, "incomplete.sqlite3"),
    Final = filename:join(Directory, "database.sqlite3"),
    read(Source, fun(Db) ->
        verify(Db, Schemas),
        create_directory(Directory),
        case esqlite3:q(Db, "VACUUM INTO ?", [unicode:characters_to_binary(Partial)]) of
            [] -> ok;
            _ -> fail("SQLite could not finish the copy. Choose a new destination after checking storage.")
        end
    end),
    read(Partial, fun(Db) -> verify(Db, Schemas) end),
    ok = file:rename(Partial, Final),
    io:format("Verified SQLite copy in ~ts~n", [Final]).

read(Source, Fun) ->
    Path = unicode:characters_to_list(filename:absname(Source)),
    Uri = "file:" ++ uri_string:quote(Path, "/") ++ "?mode=ro",
    case zev_sqlite:open(Uri) of
        {ok, Db} ->
            try Fun(Db) after zev_sqlite:close(Db) end;
        _ -> fail("Cannot open the SQLite source for reading.")
    end.

%% Pending additions are expected before an upgrade. An uninitialized file
%% must never pass as a backup, even if the entire schema could be created.
verify(Db, Schemas) ->
    maybe
        [[~"ok"]] ?= esqlite3:q(Db, "PRAGMA integrity_check(1)"),
        [] ?= esqlite3:q(Db, "SELECT 1 FROM pragma_foreign_key_check LIMIT 1"),
        [[1]] ?= esqlite3:q(Db, "SELECT 1 FROM _zev_schema LIMIT 1"),
        {ok, _} ?= zev_sqlite_schema:plan(Db, Schemas),
        ok
    else
        _ -> fail("SQLite integrity, references or schema checks failed. Use the matching application version.")
    end.

create_directory(Directory) ->
    case file:make_dir(Directory) of
        ok -> ok = file:change_mode(Directory, 8#700);
        {error, eexist} -> fail("Destination already exists. Choose a new directory.");
        _ -> fail("Cannot create destination. Check the parent directory and permissions.")
    end.

fail(Message) -> throw({database_error, Message}).
