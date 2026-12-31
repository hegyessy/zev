-module(zev_channels_consumer_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

standalone_test() ->
    ?assertEqual([], filelib:wildcard("_build/test/lib/*/ebin/*.app")),
    %% Grouping needs no running channel application or notifier.
    Idle = zev_batch:new(mailbox),
    {wait, Batch} = zev_batch:mark(Idle),
    {wait, Batch} = zev_batch:mark(Batch),
    receive
        {timeout, _, zev_batch} = Msg -> {flush, Idle} = zev_batch:handle_info(Msg, Batch)
    after 1000 -> error(missing_flush) end,
    {ok, [zev_channels]} = application:ensure_all_started(zev_channels),
    try
        ets:new(counter, [named_table, public]),
        true = ets:insert(counter, [{~"visits", 0}, {~"likes", 0}]),
        Signal = change_topics(),
        join_and_increment(Signal)
    after
        ok = application:stop(zev_channels)
    end.

change_topics() ->
    {ok, Signal, _Hub} = zev_events:subscribe([~"likes"]),
    1 = ets:update_counter(counter, ~"likes", 1),
    ok = zev_events:publish(~"likes"),
    ok = zev_events:replace(Signal, [~"visits"]),
    {#{~"count" := 0}, _} = counter:view(~"visits"),
    %% A queued wakeup from likes still requires acknowledgement.
    receive zev_events_changed -> ok = zev_events:acknowledge(Signal) end,
    {#{~"count" := 0}, _} = counter:view(~"visits"),
    Signal.

join_and_increment(Signal) ->
    {error, forbidden} = zev_channels:join(counter, guest, ~"visits", #{}),
    {ok, Pid, #{~"count" := 0}} = zev_channels:join(counter, editor, ~"visits", #{}),
    Monitor = monitor(process, Pid),
    {ok, #{~"count" := 1}} = zev_channels:request(Pid, 1, #{~"op" => ~"increment"}),
    receive zev_events_changed -> ok = zev_events:acknowledge(Signal) end,
    {#{~"count" := 1}, _} = counter:view(~"visits"),
    receive
        {zev_channel, Pid, {view, Ref, #{~"count" := 1}}} ->
            ok = zev_channels:seen(Pid, Ref)
    end,
    ok = zev_channels:leave(Pid),
    receive {'DOWN', Monitor, process, Pid, normal} -> ok end.
