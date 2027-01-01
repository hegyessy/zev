%% Only a loopback port is configurable. Never fall back to hosted Firestore.
-module(zev_firestore_emulator_tests).
-include_lib("eunit/include/eunit.hrl").

emulator_test_() ->
    case os:getenv("ZEV_FIRESTORE_EMULATOR_PORT") of
        false -> [];
        Port -> {timeout, 30, fun() -> exercise(list_to_integer(Port)) end}
    end.

exercise(Port) ->
    {ok, _} = application:ensure_all_started(zev_firestore),
    Options = #{project => ~"demo-zev", collection => ~"notes", emulator_port => Port},
    Client = zev_firestore:new(Options),
    Id = binary:encode_hex(crypto:strong_rand_bytes(16)),
    Data = #{~"title" => ~"Café", ~"tags" => [~"food", ~"travel"],
             ~"details" => #{~"rating" => 4, ~"open" => true, ~"owner" => null}},
    ?assertEqual(not_found, zev_firestore:get(Client, Id)),
    {ok, #{revision := Rev, data := Data} = Doc} = zev_firestore:create(Client, Id, Data),
    ?assertEqual({error, conflict}, zev_firestore:create(Client, Id, #{})),
    ?assertEqual({ok, Doc}, zev_firestore:get(Client, Id)),
    %% Both editors saw Rev. Only the first writer can replace the document.
    Parent = self(),
    Tag = make_ref(),
    Writers = [spawn_link(fun() ->
        Other = zev_firestore:new(Options),
        receive Tag -> ok end,
        Parent ! {Tag, zev_firestore:replace(Other, Id, Rev, #{~"writer" => N})}
    end) || N <- [1, 2]],
    [Pid ! Tag || Pid <- Writers],
    Results = [receive {Tag, Result} -> Result after 10000 -> error(timeout) end || _ <- Writers],
    [{error, conflict}, {ok, #{revision := Next, data := Saved} = Winner}] = lists:sort(Results),
    ?assertNotEqual(Rev, Next),
    ?assert(lists:member(Saved, [#{~"writer" => 1}, #{~"writer" => 2}])),
    ?assertEqual({error, conflict}, zev_firestore:delete(Client, Id, Rev)),
    ?assertEqual({ok, Winner}, zev_firestore:get(Client, Id)),
    ?assertEqual(ok, zev_firestore:delete(Client, Id, Next)),
    ?assertEqual(not_found, zev_firestore:get(Client, Id)),
    ?assertEqual({error, conflict}, zev_firestore:replace(Client, Id, Next, Data)),
    ?assertEqual({error, conflict}, zev_firestore:delete(Client, Id, Next)),
    {ok, #{revision := Fresh}} = zev_firestore:create(Client, Id, Data),
    ?assertNotEqual(Rev, Fresh),
    ?assertEqual({error, conflict}, zev_firestore:replace(Client, Id, Rev, #{})),
    ?assertEqual(ok, zev_firestore:delete(Client, Id, Fresh)).
