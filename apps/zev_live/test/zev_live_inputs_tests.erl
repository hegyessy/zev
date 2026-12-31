-module(zev_live_inputs_tests).
-behaviour(zev_live).
-include_lib("eunit/include/eunit.hrl").
-export([mount/1, handle_event/3, handle_info/2, render/1, outputs/1]).

declarations_test() ->
    ?assert(is_function(zev_live:components(pair()), 2)),
    Bad = fun(Specs, Reason) ->
        ?assertError({invalid_option, live, inputs, Reason}, zev_live:components(Specs))
    end,
    Bad(#{~"a" => receiver(~"a")}, cycle),
    Bad(#{~"a" => receiver(~"b"), ~"b" => receiver(~"c"), ~"c" => receiver(~"a")}, cycle),
    Bad(#{~"copy" => receiver(~"absent")}, unknown_source),
    Bad(#{~"date" => zev_live_read_only_fixture, ~"copy" => receiver(~"date")}, missing_outputs),
    Bad((pair())#{~"copy" := (receiver(~"date"))#{module := zev_live_no_info_fixture}}, missing_handle_info),
    [Bad((pair())#{~"copy" := #{module => ?MODULE, inputs => I}}, invalid_inputs) ||
        I <- [[], #{~"foreign" => {~"date", value}}, #{watch => {~"date", ~"value"}}, #{watch => wrong}]].

%% A process message can change an output with no change in HTML or event ack.
%% The private value never belongs in the snapshot, even for the first frame.
output_only_change_and_replacement_test() ->
    with_components(pair(), fun(Doc, Tag) ->
        Date = mounted(Tag, ~"date"),
        Copy = mounted(Tag, ~"copy"),
        Initial = ready(Doc),
        Value = {published, ~"private baseline"},
        Date ! {set, Value},
        input(Copy, watch, Value),
        ?assertEqual(Initial, zev_live_document:snapshot(Doc)),
        Date ! {noise, 1},
        fence(Date),
        fence(Copy),
        no_input(Copy),
        ok = zev_live_document:remount(Doc, ~"copy", 1),
        Next = mounted(Tag, ~"copy"),
        input(Next, watch, Value),
        receive {rendered, Next, FirstValue} -> ?assertEqual(Value, FirstValue)
        after 1000 -> error(no_render) end,
        ?assertNotEqual(Copy, Next),
        ?assertEqual(nomatch, binary:match(term_to_binary(ready(Doc)), ~"private baseline")),
        ok = zev_live_document:revoke(Doc, ~"date", 1),
        input(Next, watch, none),
        ?assertMatch(#{regions := #{~"date" := #{ended := true}}}, ready(Doc))
    end).

access_checked_between_input_callbacks_test() ->
    Permission = atomics:new(1, []),
    CopySpec = (spec())#{
        authorize := fun(_) -> atomics:get(Permission, 1) =:= 0 end,
        inputs => #{a => {~"date", value}, b => {~"date", value}}},
    with_components((pair())#{~"copy" := CopySpec}, fun(Doc, Tag) ->
        Copy = mounted(Tag, ~"copy"),
        ready(Doc),
        Copy ! {revoke_next, Permission},
        fence(Copy),
        Ref = monitor(process, Copy),
        ok = zev_live_document:event(Doc, ~"date", 1, 1, ~"choose", #{}),
        receive {input, Copy, _, chosen} -> ok after 1000 -> error(no_input) end,
        receive {'DOWN', Ref, process, Copy, _} -> ok after 1000 -> error(not_revoked) end,
        no_input(Copy),
        ?assertMatch(#{regions := #{~"copy" := #{ended := true}, ~"date" := #{ack := 1}}}, ready(Doc))
    end).

blocked_receiver_only_needs_the_latest_value_test() ->
    with_components(pair(), fun(Doc, Tag) ->
        Date = mounted(Tag, ~"date"),
        Copy = mounted(Tag, ~"copy"),
        ready(Doc),
        Copy ! hold,
        receive {waiting, Copy} -> ok after 1000 -> error(not_blocked) end,
        [Date ! {set, N} || N <- lists:seq(1, 50)],
        fence(Date),
        ?assertMatch({message_queue_len, Len} when Len < 5, process_info(Copy, message_queue_len)),
        Copy ! resume,
        input(Copy, watch, 50),
        fence(Copy),
        no_input(Copy),
        %% Forget queued values on source loss, even if the old worker
        %% successfully published a new one before it was retired.
        Copy ! hold,
        receive {waiting, Copy} -> ok after 1000 -> error(not_blocked) end,
        Date ! {set, 51},
        fence(Date),
        ok = zev_live_document:revoke(Doc, ~"date", 1),
        Copy ! resume,
        input(Copy, watch, none),
        fence(Copy),
        no_input(Copy)
    end).

source_loss_and_recovery_test() ->
    with_components(pair(), fun(Doc, Tag) ->
        Date = mounted(Tag, ~"date"),
        Copy = mounted(Tag, ~"copy"),
        Date ! {set, first},
        input(Copy, watch, first),
        exit(Date, kill),
        input(Copy, watch, none),
        Next = mounted(Tag, ~"date"),
        Next ! {set, second},
        input(Copy, watch, second),
        Next ! {set, oversized},
        input(Copy, watch, none),
        ?assertMatch(#{regions := #{~"date" := #{failed := true}, ~"copy" := #{instance := 1}}}, ready(Doc))
    end).

same_module_scoped_by_placement_test() ->
    Specs = (pair())#{~"card" => spec(), ~"other" => receiver(~"card"),
        ~"summary" => receiver(~"copy")},
    with_components(Specs, fun(Doc, Tag) ->
        Date = mounted(Tag, ~"date"),
        Copy = mounted(Tag, ~"copy"),
        Other = mounted(Tag, ~"other"),
        Summary = mounted(Tag, ~"summary"),
        ready(Doc),
        Date ! {set, mine},
        input(Copy, watch, mine),
        input(Summary, watch, mine),
        fence(Other),
        no_input(Other),
        ok = zev_live_document:revoke(Doc, ~"copy", 1),
        input(Summary, watch, none)
    end).

only_selected_endpoints_participate_test() ->
    with_components(#{~"copy" => receiver(~"date")}, fun(Doc, Tag) ->
        Pid = mounted(Tag, ~"copy"),
        ?assertMatch(#{regions := #{~"copy" := #{html := ~"view"}}}, ready(Doc)),
        no_input(Pid)
    end),
    with_components(#{~"date" => spec()}, fun(Doc, Tag) ->
        Date = mounted(Tag, ~"date"),
        Date ! {set, oversized},
        fence(Date),
        ?assertMatch(#{regions := #{~"date" := #{instance := 1}}}, ready(Doc))
    end).

pair() -> #{~"date" => spec(), ~"copy" => receiver(~"date")}.
spec() -> #{module => ?MODULE, authorize => fun(_) -> true end}.
receiver(Id) -> (spec())#{inputs => #{watch => {Id, value}}}.

with_components(Specs, Fun) ->
    {ok, _} = application:ensure_all_started(zev_live),
    Tag = make_ref(),
    Args = #{components => Specs, authorize => fun() -> true end,
        context => #{observer => self(), tag => Tag}, topic => Tag},
    {ok, Doc} = zev_live_document:start_link(self(), Args),
    try Fun(Doc, Tag)
    after gen_server:stop(Doc) end.

mounted(Tag, Id) ->
    receive {mounted, Tag, Id, Pid} -> Pid after 1000 -> error({missing_mount, Id}) end.
input(Pid, Key, Expected) ->
    receive {input, Pid, Key, Value} -> ?assertEqual(Expected, Value)
    after 1000 -> error({missing_input, Key}) end.
no_input(Pid) ->
    receive {input, Pid, _, _} -> error(unexpected_input) after 0 -> ok end.
fence(Pid) ->
    Pid ! fence,
    receive {fence, Pid} -> ok after 1000 -> error(worker_blocked) end.
ready(Doc) -> ready(Doc, 100).
ready(_, 0) -> error(mount_timeout);
ready(Doc, N) ->
    #{regions := Regions} = State = zev_live_document:snapshot(Doc),
    case [Id || {Id, #{pending := true}} <- maps:to_list(Regions)] of
        [] -> State;
        _ -> timer:sleep(5), ready(Doc, N - 1)
    end.

mount(#{observer := Observer, tag := Tag, live := #{region := Id}}) ->
    Observer ! {mounted, Tag, Id, self()},
    {ok, #{observer => Observer, value => none}}.
render(#{observer := Observer, value := Value}) ->
    Observer ! {rendered, self(), Value},
    ~"view".
outputs(#{value := oversized}) -> #{value => binary:copy(~"x", 100000)};
outputs(#{value := V}) -> #{value => V}.
handle_event(~"choose", _, S) -> {ok, S#{value := chosen}}.
handle_info({input, K, V}, #{observer := Observer} = S) ->
    Observer ! {input, self(), K, V},
    case S of
        #{revoke := Flag} -> atomics:put(Flag, 1, 1);
        _ -> ok
    end,
    {ok, S#{value := V}};
handle_info({revoke_next, Flag}, S) -> {ok, S#{revoke => Flag}};
handle_info({set, V}, S) -> {ok, S#{value := V}};
handle_info({noise, N}, S) -> {ok, S#{noise => N}};
handle_info(hold, #{observer := Observer} = S) ->
    Observer ! {waiting, self()},
    receive resume -> {ok, S} end;
handle_info(fence, #{observer := Observer} = S) ->
    Observer ! {fence, self()},
    {ok, S}.
