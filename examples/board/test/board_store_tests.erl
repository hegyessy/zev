-module(board_store_tests).
-include("board_pg.hrl").
-include_lib("eunit/include/eunit.hrl").

check(Adapter, Database) ->
    {ok, _} = application:ensure_all_started(Adapter),
    ok = board_store:install(Adapter, Database),
    Open = fun() -> zev_store:open(Adapter, Database, board_store:models()) end,
    {ok, A} = Open(),
    {ok, B} = Open(),
    Alice = {~"alice", fun() -> true end},
    Bob = {~"bob", fun() -> true end},
    Key = ~"00000000-1111-2222-3333-444444444444",
    Move = #{~"key" => Key, ~"revision" => 0, ~"column" => ~"doing"},
    First = #{revision => 1, column => ~"doing"},
    try
        ?assertEqual({error, invalid}, board_store:move(A, Alice, Move#{~"key" := ~"short"})),
        ?assertEqual({error, invalid}, board_store:move(A, Alice, Move#{~"other" => 2})),
        %% Force an abort after both statements. Neither write may survive.
        ?assertEqual(abort, zev_store:transaction(A, fun(Tx) ->
            {ok, {applied, _}} = board_store:locked(Tx, element(2, Alice), ~"abort", 0, ~"done"),
            abort
        end)),
        ?assertEqual({ok, []}, zev_store:all(A, board_receipt)),
        ?assertMatch({ok, #{revision := 0}}, board_store:read(B)),
        %% Hold the first writer after the lock while the duplicate starts.
        Owner = self(),
        Wait = fun() -> Owner ! {locked, self()}, receive go -> true after 3000 -> false end end,
        P = spawn_link(fun() -> Owner ! {first, board_store:move(A, {~"alice", Wait}, Move)} end),
        receive {locked, P} -> ok after 3000 -> error(no_lock) end,
        %% Wait for the competing writer's real lock timeout. It cannot
        %% even reach authorization before the first writer commits.
        Probe = fun() -> Owner ! premature, true end,
        ?assertEqual({error, busy}, board_store:move(B, {~"alice", Probe}, Move)),
        receive premature -> error(missing_lock) after 0 -> ok end,
        P ! go,
        receive {first, R} -> ?assertEqual({ok, {applied, First}}, R) after 3000 -> error(first) end,
        ?assertEqual({ok, {replayed, First}}, board_store:move(B, Alice, Move)),
        ?assertEqual({error, key_reused}, board_store:move(B, Alice, Move#{~"column" := ~"done"})),
        ?assertEqual(not_found, board_store:receipt(A, Bob, Key)),
        ?assertEqual({error, conflict}, board_store:move(B, Bob, Move)),
        ?assertMatch({ok, {applied, _}}, board_store:move(B, Bob, Move#{~"revision" := 1})),
        Denied = {~"alice", fun() -> false end},
        ?assertEqual({error, forbidden}, board_store:move(A, Denied, Move)),
        ?assertEqual({error, forbidden}, board_store:receipt(B, Denied, Key)),
        ?assertEqual({error, forbidden}, board_store:move(B, {~"alice", fun() -> error(down) end}, Move))
    after zev_store:close(A), zev_store:close(B) end,
    ok = board_store:install(Adapter, Database),
    {ok, C} = Open(),
    try
        ?assertEqual({ok, First}, board_store:receipt(C, Alice, Key)),
        ?assertEqual({ok, {replayed, First}}, board_store:move(C, Alice, Move)),
        ?assertMatch({ok, #{revision := 2}}, board_store:read(C)),
        ?assertMatch({ok, [_, _]}, zev_store:all(C, board_receipt))
    after zev_store:close(C) end.

sqlite_test_() ->
    {timeout, 20, fun() -> check(zev_sqlite, filename:join(os:getenv("BOARD_TMP"), "test.db")) end}.

postgres_test_() ->
    case os:getenv("BOARD_TEST_PG_PORT") of
        false -> [];
        Port ->
            {timeout, 20, fun() ->
                {ok, _} = application:ensure_all_started(zev_postgres),
                Conn = board_connection(Port),
                check_untrusted(Conn),
                {ok, C} = epgsql:connect(Conn),
                Name = <<"board_", (binary:encode_hex(crypto:strong_rand_bytes(8), lowercase))/binary>>,
                {ok, [], []} = epgsql:squery(C, [~"CREATE SCHEMA ", Name]),
                try check(zev_postgres, #{connection => Conn, schema => Name})
                after
                    epgsql:squery(C, [~"DROP SCHEMA ", Name, ~" CASCADE"]),
                    epgsql:close(C)
                end
            end}
    end.

check_untrusted(#{ssl_opts := Options} = Conn) ->
    case os:getenv("BOARD_TEST_PG_WRONG_CA") of
        false -> ok;
        Path ->
            Wrong = lists:keyreplace(cacertfile, 1, Options, {cacertfile, Path}),
            %% epgsql links the caller to its connection process. Isolate
            %% the expected TLS shutdown from the rest of the store test.
            {Pid, Ref} = spawn_monitor(fun() ->
                process_flag(trap_exit, true),
                {error, {ssl_negotiation_failed, {tls_alert, {unknown_ca, _}}}} =
                    epgsql:connect(Conn#{ssl_opts := Wrong, password := "unused"})
            end),
            receive
                {'DOWN', Ref, process, Pid, Why} -> ?assertEqual(normal, Why)
            after 5000 -> error(tls_check_timeout)
            end
    end.
