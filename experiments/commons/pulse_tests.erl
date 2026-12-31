-module(pulse_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

independent_sources_test() ->
    Before = pulse_feed:read(api),
    ok = sys:suspend(pulse_edge),
    try
        ok = pulse_feed:record(api, 170),
        ?assertEqual(maps:get(count, Before) + 1, maps:get(count, pulse_feed:read(api)))
    after sys:resume(pulse_edge) end.

%% An update on an unwatched feed must not wake a reader. A final update
%% on the watched source must arrive even when the producer goes idle.
selected_source_test_() ->
    {spawn, fun() ->
        {ok, State} = pulse:mount(#{request => #{path => ~"/pulse/jobs"}, live => #{connected => true}}),
        ok = pulse_feed:record(edge, 24),
        receive zev_events_changed -> error(unrelated_wakeup) after 60 -> ok end,
        #{count := Start} = pulse_feed:read(jobs),
        [ok = pulse_feed:record(jobs, V) || V <- lists:seq(1, 100)],
        receive zev_events_changed -> ok after 1000 -> error(no_update) end,
        {ok, Next} = pulse:handle_info(zev_events_changed, State),
        #{readings := [{jobs, #{count := N, latest := 100, samples := Samples}}]} = Next,
        ?assertEqual(Start + 100, N),
        ?assertEqual(lists:seq(100, 53, -1), Samples),
        Html = iolist_to_binary(pulse:render(Next)),
        ?assertNotEqual(nomatch, binary:match(Html, ~B|id="jobs"|)),
        ?assertEqual(nomatch, binary:match(Html, ~B|id="edge"|)),
        ?assertNotEqual(nomatch, binary:match(Html, ~B|<strong>98 ms</strong>|)),
        ok = pulse_feed:record(jobs, 0),
        receive zev_events_changed -> ok after 1000 -> error(no_rearm) end,
        {ok, Final} = pulse:handle_info(zev_events_changed, Next),
        ?assertMatch(#{readings := [{jobs, #{latest := 0}}]}, Final)
    end}.

totals_test() ->
    #{count := N, sum := Sum} = pulse_feed:read(edge),
    Parent = self(),
    Workers = [spawn_link(fun() ->
        [ok = pulse_feed:record(edge, I) || _ <- lists:seq(1, 25)],
        Parent ! {self(), done}
    end) || I <- lists:seq(1, 8)],
    [receive {Pid, done} -> ok after 1000 -> error(timeout) end || Pid <- Workers],
    #{count := Last, sum := Total} = pulse_feed:read(edge),
    ?assertEqual({N + 200, Sum + 900}, {Last, Total}).

switch_pending_test_() ->
    {spawn, fun() ->
        {ok, State} = pulse:mount(#{request => #{path => ~"/pulse/jobs"}, live => #{connected => true}}),
        Switch = fun(Path, S) -> pulse:handle_event(~"watch", #{~"path" => Path}, S) end,
        ?assertEqual({ok, State}, Switch(~"/board", State)),
        ok = zev_events:publish({pulse, jobs}),
        {ok, Api} = Switch(~"/pulse/api", State),
        ?assertEqual([{api, pulse_feed:read(api)}], maps:get(readings, Api)),
        ok = pulse_feed:record(api, 107),
        receive zev_events_changed -> ok after 500 -> error(missing) end,
        {ok, Updated} = pulse:handle_info(zev_events_changed, Api),
        ?assertMatch(#{readings := [{api, #{latest := 107}}]}, Updated),
        ?assertNot(lists:member(self(), pg:get_local_members(zev_events_pg, {pulse, jobs}))),
        {ok, All} = Switch(~"/pulse", Updated),
        ?assertEqual([edge, api, jobs], [S || {S, _} <- maps:get(readings, All)])
    end}.
