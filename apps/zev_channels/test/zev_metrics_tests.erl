-module(zev_metrics_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

lifetime_test() ->
    ?assertEqual(disabled, zev_metrics:snapshot()),
    ?assertEqual(done, zev_metrics:read(fun() -> done end)),
    ok = zev_metrics:attach(),
    try
        ?assertEqual({error, already_attached}, zev_metrics:attach()),
        Parent = self(),
        spawn(fun() -> Parent ! {result, zev_metrics:detach()} end),
        receive {result, Result} -> ?assertEqual({error, not_owner}, Result)
        after 1000 -> error(timeout) end,
        Secret = make_ref(),
        ?assertEqual(Secret, zev_metrics:read(fun() -> Secret end)),
        ?assertThrow(Secret, zev_metrics:read(fun() -> throw(Secret) end)),
        ?assertError(example, zev_metrics:read(fun() -> error(example) end)),
        ?assertExit(example, zev_metrics:read(fun() -> exit(example) end)),
        #{read_us := #{count := 1, max := T, total := T}} = zev_metrics:snapshot()
    after zev_metrics:detach() end,
    ?assertEqual(disabled, zev_metrics:snapshot()),
    ?assertEqual(ok, zev_metrics:detach()).

concurrent_publishers_test_() -> {spawn, fun concurrent_publishers/0}.

concurrent_publishers() ->
    {ok, _} = application:ensure_all_started(zev_channels),
    Private = {private_topic, make_ref()},
    {ok, Flag, _} = zev_events:subscribe([Private]),
    ok = zev_metrics:attach(),
    try
        Publishers = [spawn_monitor(fun() ->
            lists:foreach(fun(_) -> zev_events:publish(Private) end, lists:seq(1,100))
        end) || _ <- lists:seq(1,16)],
        [receive {'DOWN', M, process, P, normal} -> ok after 1000 -> error(timeout) end
            || {P, M} <- Publishers],
        receive zev_events_changed -> ok after 1000 -> error(no_wakeup) end,
        self() ! marker,
        ok = zev_events:acknowledge(Flag),
        receive marker -> ok end,
        receive zev_events_changed -> error(duplicate) after 0 -> ok end,
        Stats = zev_metrics:snapshot(),
        #{publications := 1600, publish_us := #{count := 1600, total := Total, max := Max},
          wakeups := 1, combined := 1599, wakeup_us := #{count := 1},
          queue_messages := #{count := 1, max := Depth}} = Stats,
        ?assert(Depth >= 1),
        ?assert(Total >= Max),
        %% Only fixed metric names and numbers survive publication.
        ?assertEqual(nomatch, binary:match(term_to_binary(Stats), ~"private_topic")),
        ?assertEqual(17, map_size(Stats)),
        ?assert(lists:all(fun
            (N) when is_integer(N) -> N >= 0;
            (#{count := C, total := T, max := H} = Sample) ->
                map_size(Sample) =:= 3 andalso lists:all(fun is_integer/1, [C,T,H])
        end, maps:values(Stats)))
    after zev_metrics:detach() end.

pending_across_detach_test_() -> {spawn, fun pending_across_detach/0}.

pending_across_detach() ->
    {ok, _} = application:ensure_all_started(zev_channels),
    Topic = make_ref(),
    {ok, Flag, _} = zev_events:subscribe([Topic]),
    ok = zev_metrics:attach(),
    try
        ok = zev_events:publish(Topic),
        receive zev_events_changed -> ok after 1000 -> error(no_wakeup) end,
        Start = zev_metrics:stamp(),
        ok = zev_metrics:detach(),
        ok = zev_metrics:attach(),
        %% A publisher completing after reattachment must not contribute
        %% any part of its old fan-out to the new window.
        ok = zev_metrics:published(Start, 12, 34),
        ok = zev_events:acknowledge(Flag),
        #{publications := 0, wakeups := 0, combined := 0, wakeup_us := #{count := 0}} = zev_metrics:snapshot(),
        ok = zev_events:publish(Topic),
        receive zev_events_changed -> ok after 1000 -> error(no_wakeup) end,
        ok = zev_events:acknowledge(Flag),
        #{publications := 1, wakeup_us := #{count := 1}} = zev_metrics:snapshot()
    after zev_metrics:detach() end.
