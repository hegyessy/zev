-module(zev_temporary_tests).
-include_lib("eunit/include/eunit.hrl").

store_test_() ->
    SQLite = fun(Test) -> zev_store:temporary(library:models(), Test) end,
    Backends = case zev_pg_test:enabled() of
        false -> [{sqlite, SQLite}];
        true ->
            Conn = zev_pg_test:connection(),
            Pg = fun(Test) ->
                zev_store:temporary({zev_postgres, Conn}, library:models(), Test)
            end,
            [{sqlite, SQLite}, {postgres, Pg}]
    end,
    [{atom_to_list(Adapter) ++ " " ++ atom_to_list(Name), fun() -> Case(Run) end}
        || {Adapter, Run} <- Backends,
           {Name, Case} <- [{namesakes, fun namesakes/1},
                            {isolation, fun isolation/1},
                            {cleanup, fun cleanup/1}, {abandoned, fun abandoned/1}]].

namesakes(Run) ->
    Run(fun(S) ->
        #{today := Today, first := A, second := B} = library_fixtures:namesakes(S),
        {ok, Rows} = library:overdue_by_member(S, Today),
        ByName = #{Name => N || #{name := Name, books := N} <:- Rows},
        ?assertEqual(#{~"Ada Lee" => 1}, ByName),
        ById = #{Id => N || #{member_id := Id, books := N} <:- Rows},
        ?assertEqual(#{A => 2, B => 1}, ById),
        ?assertEqual([{A, ~"D1", {2026,12,16}, null},
                      {A, ~"E1", {2026,12,18}, null},
                      {B, ~"D2", {2026,12,19}, null},
                      {B, ~"R1", Today, null},
                      {B, ~"P1", {2026,12,15}, {2026,12,14}}],
                     library_fixtures:ledger(S)),
        ?assertEqual({ok, []}, zev_store:plan(S))
    end).

%% Keep the first store open until the second has committed and closed.
%% Both use the same unique catalogue numbers and independent identities.
isolation(Run) ->
    Parent = self(),
    Run(fun(S) ->
        Fixture = library_fixtures:namesakes(S),
        Before = library_fixtures:ledger(S),
        {Pid, Ref} = spawn_monitor(fun() ->
            Other = Run(fun(T) ->
                [] = library_fixtures:ledger(T),
                Fixture = library_fixtures:namesakes(T),
                Before = library_fixtures:ledger(T),
                {ok, 1} = library:extend_due_date(T, {2026,12,16}, {2026,12,22}),
                Parent ! {self(), library_fixtures:ledger(T)},
                receive finish -> T after 2000 -> error(timeout) end
            end),
            {error, unavailable} = zev_store:all(Other, library_book)
        end),
        try
            receive
                {Pid, After} -> ?assertMatch([{_, ~"D1", {2026,12,22}, null} | _], After);
                {'DOWN', Ref, process, Pid, Failure} -> error(Failure)
            after 3000 -> error(timeout)
            end,
            ?assertEqual(Before, library_fixtures:ledger(S))
        after Pid ! finish end,
        receive {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(normal, Reason)
        after 2000 -> error(timeout)
        end,
        ?assertEqual(Before, library_fixtures:ledger(S))
    end).

cleanup(Run) ->
    try Run(fun(S) ->
        library_fixtures:namesakes(S),
        throw({stop, S})
    end) of
        _ -> error(expected_throw)
    catch throw:{stop, Closed} ->
        ?assertEqual({error, unavailable}, zev_store:all(Closed, library_book))
    end,
    ?assertEqual([], Run(fun library_fixtures:ledger/1)).

%% An assertion failed while a worker still held the transaction.
abandoned(Run) ->
    Parent = self(),
    try Run(fun(S) ->
        {Worker, Ref} = spawn_monitor(fun() ->
            Result = zev_store:transaction(S, fun(_Tx) ->
                Parent ! {self(), ready},
                receive finish -> ok after 3000 -> error(timeout) end
            end),
            {error, unavailable} = Result
        end),
        receive {Worker, ready} -> throw({stop, S, Worker, Ref})
        after 2000 -> error(timeout)
        end
    end)
    catch throw:{stop, Closed, Pid, Monitor} ->
        try ?assertEqual({error, unavailable}, zev_store:all(Closed, library_book))
        after Pid ! finish end,
        receive {'DOWN', Monitor, process, Pid, Reason} -> ?assertEqual(normal, Reason)
        after 2000 -> error(timeout)
        end
    end.

%% Include the journal, indexes and identity sequences in the check.
temporary_tables_test_() ->
    case zev_pg_test:enabled() of
        false -> [];
        true -> fun() ->
            Backend = {zev_postgres, zev_pg_test:connection()},
            zev_store:temporary(Backend, library:models(), fun(S) ->
                {ok, Objects} = zev_store:transaction(S, fun(Tx) ->
                    zev_sql:select(Tx, ~"""
                        SELECT relname::text, relpersistence::text
                        FROM pg_class WHERE relnamespace = pg_my_temp_schema()
                        """, [])
                end),
                ?assert(lists:member({~"_zev_schema", ~"t"}, Objects)),
                [?assert(lists:member({atom_to_binary(Table), ~"t"}, Objects))
                    || M <- library:models(), #{table := Table} <- [M:schema()]],
                ?assertEqual([], [Obj || {_, Kind} = Obj <- Objects, Kind =/= ~"t"])
            end)
        end
    end.
