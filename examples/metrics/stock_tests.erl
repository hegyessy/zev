-module(stock_tests).
-moduledoc false.
-behaviour(zev_channels).
-export([authorize/3, init/3, view/1, handle_request/2]).
-include_lib("eunit/include/eunit.hrl").

%% A clerk watches the current stock. The publisher owns the table.
authorize(clerk, stock, _) -> true;
authorize(_, _, _) -> false.

init(clerk, stock, #{table := Table}) ->
    {ok, Table, #{topics => [stock]}}.

view(Table) ->
    Count = zev_metrics:read(fun() ->
        [{boxes, N, Delay}] = ets:lookup(Table, boxes),
        case Delay of 0 -> ok; _ -> timer:sleep(Delay) end,
        N
    end),
    {#{boxes => Count}, Table}.

handle_request(_, Table) -> {error, forbidden, Table}.

stock(Table, N, Delay) ->
    true = ets:insert(Table, {boxes, N, Delay}),
    ok = zev_events:publish(stock).

update(Pid, N) ->
    receive {zev_channel, Pid, {view, Ref, #{boxes := N}}} -> Ref
    after 1000 -> error({missing_stock, N}) end.

with_clerk(Run) ->
    ?assertEqual([], filelib:wildcard("_build/test/lib/*/ebin/*.app")),
    {ok, [zev_channels]} = application:ensure_all_started(zev_channels),
    Table = ets:new(inventory, []),
    try
        true = ets:insert(Table, {boxes, 0, 0}),
        {ok, Pid, #{boxes := 0}} = zev_channels:join(?MODULE, clerk, stock, #{table => Table}),
        Watch = monitor(process, Pid),
        try Run(Table, Pid)
        after
            %% The worker processes earlier acknowledgements before leave.
            ok = zev_channels:leave(Pid),
            receive {'DOWN', Watch, process, Pid, normal} -> ok after 1000 -> error(still_joined) end
        end
    after
        ets:delete(Table),
        application:stop(zev_channels)
    end.

diagnosis_test() ->
    diagnose(slow_read, 40, 0),
    diagnose(slow_subscriber, 0, 40).

diagnose(Case, ReadDelay, SeenDelay) ->
    with_clerk(fun(Table, Pid) ->
        ok = zev_metrics:attach(),
        stock(Table, 1, ReadDelay),
        First = update(Pid, 1),
        %% Two writes while the clerk is still applying the first update.
        stock(Table, 2, 0),
        stock(Table, 3, 0),
        timer:sleep(SeenDelay),
        ok = zev_channels:seen(Pid, First),
        ok = zev_channels:seen(Pid, update(Pid, 3))
    end),
    #{publications := 3, wakeups := 2, combined := 1,
      read_us := #{count := 2, max := Read},
      channel_seen_us := #{count := 2, max := Seen}} = zev_metrics:snapshot(),
    io:format(user, "~p  read_us=~B  channel_seen_us=~B~n", [Case, Read, Seen]),
    ok = zev_metrics:detach(),
    ?assertEqual(disabled, zev_metrics:snapshot()).

stalled_observer_test() ->
    Parent = self(),
    {Observer, Watch} = spawn_monitor(fun() ->
        ok = zev_metrics:attach(),
        Parent ! ready,
        receive crash -> exit(observer_failed) end
    end),
    try
        receive ready -> ok after 1000 -> error(no_observer) end,
        with_clerk(fun(Table, Pid) ->
            stock(Table, 1, 0),
            First = update(Pid, 1),
            [stock(Table, N, 0) || N <- lists:seq(2, 10001)],
            ok = zev_channels:seen(Pid, First),
            Latest = update(Pid, 10001),
            #{channel_syncs := 1, publications := 10001, wakeups := 2, combined := 9999} = zev_metrics:snapshot(),
            ?assertEqual({message_queue_len, 0}, process_info(Observer, message_queue_len)),
            Observer ! crash,
            receive {'DOWN', Watch, process, Observer, observer_failed} -> ok
            after 1000 -> error(observer_still_running) end,
            ?assertEqual(disabled, zev_metrics:snapshot()),
            ok = zev_channels:seen(Pid, Latest),
            stock(Table, 10002, 0),
            ok = zev_channels:seen(Pid, update(Pid, 10002))
        end)
    after exit(Observer, kill) end.
