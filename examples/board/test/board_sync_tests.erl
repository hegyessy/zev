-module(board_sync_tests).
-include_lib("eunit/include/eunit.hrl").

reconcile_test_() ->
    {timeout, 15, fun() ->
        {ok, _} = application:ensure_all_started(zev_channels),
        {ok, _} = application:ensure_all_started(zev_sqlite),
        File = filename:join(os:getenv("BOARD_TMP"), "reconcile.db"),
        ok = board_store:install(zev_sqlite, File),
        {ok, Pool} = zev_pool:start_link(board_pool, fun() ->
            #{models => board_store:models(), database => File}
        end),
        {ok, Db} = zev_store:open(File, board_store:models()),
        {ok, Sync} = board_sync:start_link(),
        try
            {ok, _, _} = zev_events:subscribe([board]),
            %% Write from another connection without sending changed/1.
            {ok, {applied, _}} = board_store:move(Db, {~"actor", fun() -> true end},
                #{~"key" => ~"abcdefghijklmnop", ~"revision" => 0, ~"column" => ~"doing"}),
            wait_revision(1, 50),
            %% No session authority or socket gate in this pool-only fixture.
            #{ready := false, pool := #{idle := Idle, borrowed := Borrowed},
                admission := unavailable} = board_site:status(),
            ?assertEqual(1, Idle + Borrowed),
            receive zev_events_changed -> ok after 1000 -> error(no_notification) end
        after
            gen_server:stop(Sync), zev_store:close(Db), gen_server:stop(Pool)
        end
    end}.

wait_revision(_, 0) -> error(no_reconciliation);
wait_revision(V, N) ->
    case sys:get_state(board_sync) of
        V -> ok;
        _ -> timer:sleep(100), wait_revision(V, N - 1)
    end.
