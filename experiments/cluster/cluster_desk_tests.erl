-module(cluster_desk_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

grouped_topics_test() ->
    {ok, Pid} = cluster_desk:start_link(~"group"),
    try
        ok = zev_metrics:attach(),
        {ok, East} = cluster_desk:grant(1),
        {ok, West} = cluster_desk:grant(4),
        ok = sys:suspend(Pid),
        Reqs = try
            [gen_server:send_request(Pid, {edit, G, I, F, ~"Update"})
                || {G, I, F} <- [{East, 1, reply}, {East, 3, reply},
                                  {East, 2, reply}, {West, 1, note}]]
        after ok = sys:resume(Pid) end,
        [{reply, ok} = gen_server:receive_response(R, 1000) || R <- Reqs],
        #{edits := 4} = cluster_desk:command(#{~"desk" => ~"stats"}),
        %% East agents and two customer accounts, West agents only.
        ?assertMatch(#{publications := 4}, zev_metrics:snapshot())
    after
        ok = zev_metrics:detach(),
        gen_server:stop(Pid)
    end.

visibility_test_() ->
    [{spawn, fun() -> visibility(Mode) end} || Mode <- [~"base", ~"cache", ~"group", ~"both"]].

visibility(Mode) ->
    {ok, Pid} = cluster_desk:start_link(Mode),
    try
        {ok, A} = cluster_desk:grant(1),
        {ok, B} = cluster_desk:grant(4),
        {ok, C} = cluster_desk:grant(8),
        {ok, D} = cluster_desk:grant(9),
        OtherSite = cluster_desk:read(B),
        Customer = cluster_desk:read(C),
        OtherCustomer = cluster_desk:read(D),
        ok = cluster_desk:edit(A, 1, note, ~"Internal only"),
        ?assertEqual(Customer, cluster_desk:read(C)),
        ok = cluster_desk:edit(A, 1, reply, ~"Resolved"),
        ?assertEqual(OtherSite, cluster_desk:read(B)),
        ?assertEqual(OtherCustomer, cluster_desk:read(D)),
        #{version := 1, tickets := Visible} = cluster_desk:read(C),
        ?assertEqual([#{ticket => I, reply => case I of 1 -> ~"Resolved"; _ -> ~"" end}
            || I <- lists:seq(1, 16, 2)], Visible),
        ?assertMatch(#{version := 2, tickets := [#{note := ~"Internal only"} | _]},
            cluster_desk:read(A)),
        ?assertError(badarg, ets:insert(cluster_desk, {8, {east,agent}, make_ref()})),
        %% Even the same role after a regrant cannot authorize a stale write.
        ok = cluster_desk:command(#{~"desk" => ~"downgrade", ~"user" => 1}),
        {ok, CustomerGrant} = cluster_desk:grant(1),
        ?assertEqual(cluster_desk:read(C), cluster_desk:read(CustomerGrant)),
        ok = cluster_desk:command(#{~"desk" => ~"restore", ~"user" => 1}),
        ?assertEqual(forbidden, cluster_desk:edit(A, 1, note, ~"Stale")),
        ?assertEqual(#{}, cluster_desk:read(A)),
        ?assertEqual(#{}, cluster_desk:read(CustomerGrant)),
        ?assertMatch(#{edits := 2}, cluster_desk:command(#{~"desk" => ~"stats"}))
    after gen_server:stop(Pid) end,
    ?assertEqual(undefined, ets:whereis(cluster_desk)).
