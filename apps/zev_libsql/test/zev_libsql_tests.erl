-module(zev_libsql_tests).
-include_lib("eunit/include/eunit.hrl").

server_test_() ->
    case os:getenv("ZEV_TEST_LIBSQL_PORT") of
        false -> [];
        _ -> [{timeout, 30, F} || F <- [fun authentication/0, fun lost_transaction/0, fun contention/0]]
    end.

authentication() ->
    Opts = zev_libsql_fixture:options(),
    {ok, Db} = zev_libsql_http:open(Opts),
    Body = #{requests => [#{type => execute, stmt => #{sql => ~"PRAGMA foreign_keys"}}, #{type => close}]},
    try
        {ok, Reply} = zev_libsql_http:post(Db, Body, query),
        ?assertMatch(#{~"results" := [#{~"type" := ~"ok"}, _]}, Reply)
    after zev_libsql_http:close(Db) end,
    ?assertEqual({error, unavailable}, zev_libsql:open(maps:remove(token_env, Opts))),
    {ok, Anonymous} = zev_libsql_http:open(maps:remove(token_env, Opts)),
    try ?assertEqual({error, unavailable}, zev_libsql_http:post(Anonymous, Body, query))
    after zev_libsql_http:close(Anonymous) end.

%% Model a server-side rollback with a still-valid stream. Even a caller
%% that attempts a later write must never run it in autocommit mode.
lost_transaction() ->
    Opts = zev_libsql_fixture:options(),
    {ok, Db} = zev_libsql:open(Opts),
    try
        {ok, []} = zev_libsql_hrana:standalone(Db, ~"CREATE TABLE notes(id INTEGER)", []),
        ok = zev_libsql:begin_tx(Db),
        {ok, []} = zev_libsql_hrana:query(Db, ~"ROLLBACK", []),
        ?assertEqual({error, unavailable},
            zev_libsql_hrana:query(Db, ~"INSERT INTO notes VALUES (1)", [])),
        ?assertEqual({error, unavailable}, zev_libsql:commit(Db)),
        ?assertEqual({ok, []}, zev_libsql_hrana:standalone(Db, ~"SELECT * FROM notes", []))
    after zev_libsql:close(Db) end.

%% Timing out before BEGIN returns must leave the holder in control and
%% allow the next writer to proceed once the holder releases the lock.
contention() ->
    Opts = zev_libsql_fixture:options(),
    {ok, Holder} = zev_libsql:open(Opts),
    {ok, Waiter} = zev_libsql:open(Opts#{busy_timeout => 100}),
    try
        ok = zev_libsql:begin_tx(Holder),
        ?assertEqual({error, busy}, zev_libsql:begin_tx(Waiter)),
        ok = zev_libsql:rollback(Holder),
        ok = zev_libsql:begin_tx(Waiter),
        ok = zev_libsql:commit(Waiter)
    after
        zev_libsql:close(Waiter),
        zev_libsql:close(Holder)
    end.
