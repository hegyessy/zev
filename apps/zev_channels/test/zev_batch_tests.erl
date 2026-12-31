-module(zev_batch_tests).
-include_lib("eunit/include/eunit.hrl").

%% These tests inspect the entire mailbox, including message order.
%% Give each its own process so unrelated suites cannot supply messages.
mailbox_test_() ->
    [{spawn, fun mailbox_order/0}, {spawn, fun mailbox_reset/0}].

mailbox_order() ->
    Idle = zev_batch:new(mailbox),
    self() ! queued,
    {wait, Pending} = zev_batch:mark(Idle),
    self() ! later,
    ?assertEqual(queued, next_message()),
    [{wait, Pending} = zev_batch:mark(Pending) || _ <- lists:seq(1, 100)],
    Marker = next_message(),
    ?assertMatch({timeout, _, zev_batch}, Marker),
    ?assertEqual({flush, Idle}, zev_batch:handle_info(Marker, Pending)),
    ?assertEqual(later, next_message()),
    ?assertEqual({wait, Idle}, zev_batch:handle_info(Marker, Idle)),
    receive {timeout, _, zev_batch} -> error(extra_marker) after 0 -> ok end.

mailbox_reset() ->
    %% A reload may replace a pending batch before its message arrives.
    {wait, _Retired} = zev_batch:mark(zev_batch:new(mailbox)),
    Idle = zev_batch:new(mailbox),
    {wait, New} = zev_batch:mark(Idle),
    {wait, Other} = zev_batch:mark(Idle),
    Stale = next_message(),
    Current = next_message(),
    ?assertEqual({wait, New}, zev_batch:handle_info(Stale, New)),
    ?assertEqual({wait, New}, zev_batch:handle_info(unrelated, New)),
    ?assertEqual({wait, Other}, zev_batch:handle_info(Current, Other)),
    ?assertEqual({flush, Idle}, zev_batch:handle_info(Current, New)),
    ?assertEqual({flush, Idle}, zev_batch:handle_info(next_message(), Other)).

next_message() ->
    receive Message -> Message after 1000 -> error(missing_message) end.

%% Delay handling the timeout. Even under a continuous stream of
%% updates, the original timer must still flush the most recent change.
trailing_burst_test() ->
    Idle = zev_batch:new(1),
    {wait, Pending} = zev_batch:mark(Idle),
    Timeout = next_timer(),
    lists:foreach(fun(_) ->
        ?assertEqual({wait, Pending}, zev_batch:mark(Pending))
    end, lists:seq(1, 100)),
    ?assertEqual({flush, Idle}, zev_batch:handle_info(Timeout, Pending)),
    {wait, Next} = zev_batch:mark(Idle),
    ?assertEqual({wait, Next}, zev_batch:handle_info(Timeout, Next)),
    ?assertEqual({flush, Idle}, zev_batch:handle_info(next_timer(), Next)).

leading_burst_and_quiet_window_test() ->
    Idle = zev_batch:new(1, leading),
    {flush, First} = zev_batch:mark(Idle),
    {wait, More} = zev_batch:mark(First),
    {wait, More} = zev_batch:mark(More),
    {flush, Second} = zev_batch:handle_info(next_timer(), More),
    {wait, Last} = zev_batch:mark(Second),
    {flush, Quiet} = zev_batch:handle_info(next_timer(), Last),
    ?assertEqual({wait, Idle}, zev_batch:handle_info(next_timer(), Quiet)),
    {flush, Single} = zev_batch:mark(Idle),
    ?assertEqual({wait, Idle}, zev_batch:handle_info(next_timer(), Single)).

independent_windows_test() ->
    Idle = zev_batch:new(1),
    {wait, A} = zev_batch:mark(Idle),
    First = next_timer(),
    {wait, B} = zev_batch:mark(Idle),
    Second = next_timer(),
    ?assertEqual({wait, B}, zev_batch:handle_info(First, B)),
    ?assertEqual({wait, A}, zev_batch:handle_info(Second, A)),
    ?assertEqual({flush, Idle}, zev_batch:handle_info(First, A)),
    ?assertEqual({flush, Idle}, zev_batch:handle_info(Second, B)).

immediate_test() ->
    Batch = zev_batch:new(0),
    {flush, Next} = zev_batch:mark(Batch),
    ?assertEqual({flush, Batch}, zev_batch:mark(Next)),
    receive {timeout, _, zev_batch} -> error(unexpected_marker) after 0 -> ok end.

invalid_configuration_test() ->
    ?assertError(function_clause, zev_batch:new(mailbox, leading)),
    ?assertError(function_clause, zev_batch:new(-1)),
    ?assertError(function_clause, zev_batch:new(1.5)),
    ?assertError(function_clause, zev_batch:new(10, unknown)).

next_timer() ->
    receive {timeout, _, zev_batch} = Message -> Message
    after 1000 -> error(missing_timer)
    end.
