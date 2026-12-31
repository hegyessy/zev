-module(zev_live_tests).
-behaviour(zev_live).
-include_lib("eunit/include/eunit.hrl").
-export([mount/1, handle_event/3, handle_info/2, render/1, log/2]).

invalid_declarations_keep_secrets_out_of_errors_test() ->
    Secret = private_marker(),
    Cases = [{#{module => ?MODULE, Secret => Secret}, components, unknown_keys},
        {#{module => ?MODULE, authorize => #{token => Secret}}, authorize, {expected_function, 1}},
        {#{module => ?MODULE, authorize => fun(_, _) -> Secret end}, authorize, {expected_function, 1}},
        {#{module => Secret}, module, invalid_callbacks}],
    lists:foreach(fun({Spec, Key, Expected}) ->
        try zev_live:components(#{~"title" => Spec}) of
            _ -> error(expected_configuration_failure)
        catch error:Reason:Stack ->
            ?assertEqual({invalid_option, live, Key, Expected}, Reason),
            assert_private(Secret, {Reason, Stack}),
            assert_private(Secret, unicode:characters_to_binary(
                erl_error:format_exception(error, Reason, Stack)))
        end
    end, Cases).

missing_browser_middleware_test() ->
    Live = zev_live:components(?MODULE),
    Render = fun zev_live:component/1,
    Ctx = #{request => zev_web:request(get, ~"/"), state => #{}},
    ?assertError(live_components_middleware_required, Render(Ctx)),
    ?assertError(live_components_middleware_required, zev_live:component(Ctx, ~"title")),
    Multiple = zev_live:components(#{~"title" => ?MODULE, ~"notes" => ?MODULE}),
    ?assertError(live_component_id_required, Multiple(Ctx, Render)),
    ?assertError(session_middleware_required, Live(Ctx, Render)),
    Session = #{snapshot => #{csrf => ~"token"}},
    ?assertError(csrf_middleware_required, Live(Ctx#{zev_session => Session}, Render)).

optional_info_and_explicit_events_test() ->
    with_document(zev_live_no_info_fixture, normal, fun(Doc, _) ->
        #{instance := I, ack := 0, html := ~"0"} = ready(Doc),
        Pid = receive {no_info_render, P} -> P after 1000 -> error(missing_render) end,
        Pid ! irrelevant,
        ok = event(Doc, I, 1, ~"increment"),
        ?assertMatch(#{instance := I, ack := 1, html := ~"1"}, view(Doc)),
        receive {no_info_render, Pid} -> ok after 1000 -> error(missing_update) end,
        receive {no_info_render, Pid} -> error(redundant_render) after 0 -> ok end,
        Ref = monitor(process, Pid),
        ?assertException(exit, _, event(Doc, I, 2, ~"unknown")),
        down(Ref, Pid)
    end).

callback_and_render_share_one_deadline_test() -> with_deadline(fun() ->
    with_worker(fun(Doc, Pid, I) ->
        ok = event(Doc, I, 1, ~"quick"),
        ?assertMatch(#{ack := 1, html := ~"quick"}, view(Doc)),
        Ref = monitor(process, Pid),
        %% Each step fits in the budget on its own. Their sum exceeds it.
        ?assertException(exit, _, event(Doc, I, 2, ~"slow")),
        ?assertEqual(killed, down(Ref, Pid))
    end)
end).

blocked_callbacks_obey_configured_deadline_test() -> with_deadline(fun() ->
    lists:foreach(fun(Kind) ->
        with_worker(fun(Doc, Pid, I) ->
            Ref = monitor(process, Pid),
            case Kind of
                info -> Pid ! block;
                event -> ?assertException(exit, _, event(Doc, I, 1, ~"block"))
            end,
            ?assertEqual(killed, down(Ref, Pid))
        end)
    end, [info, event])
end).

completed_operation_survives_delayed_watchdog_test() -> with_deadline(fun() ->
    with_worker(fun(Doc, Pid, I) ->
        #{watch := Watch} = sys:get_state(Pid),
        true = erlang:suspend_process(Watch),
        try
            ok = event(Doc, I, 1, ~"quick"),
            %% Both busy and idle reach the watchdog after the deadline.
            timer:sleep(250)
        after erlang:resume_process(Watch) end,
        wait_for_watchdog(Watch, 100),
        ok = event(Doc, I, 2, ~"quick"),
        ?assertMatch(#{ack := 2, instance := I}, view(Doc))
    end)
end).

wait_for_watchdog(_, 0) -> error(watchdog_did_not_drain);
wait_for_watchdog(Watch, Attempts) ->
    case process_info(Watch, message_queue_len) of
        {message_queue_len, 0} -> ok;
        undefined -> error(watchdog_exited);
        _ -> timer:sleep(5), wait_for_watchdog(Watch, Attempts - 1)
    end.

with_deadline(Fun) ->
    Previous = application:get_env(zev_live, limits),
    ok = application:set_env(zev_live, limits, #{callback_timeout_ms => 200}),
    try Fun()
    after
        case Previous of
            undefined -> application:unset_env(zev_live, limits);
            {ok, Value} -> application:set_env(zev_live, limits, Value)
        end
    end.

queue_bound_test() -> with_worker(fun(_, Pid, _) ->
    Ref = monitor(process, Pid),
    Pid ! block,
    receive {blocked, Pid} -> ok after 1000 -> error(callback_not_started) end,
    [Pid ! queued || _ <- lists:seq(1, 200)],
    ?assertEqual(killed, down(Ref, Pid))
end).

queue_bound_with_fast_callbacks_test() -> with_worker(fun(_, Pid, _) ->
    Ref = monitor(process, Pid),
    %% A steady stream of short operations must not starve the queue check.
    [Pid ! rapid || _ <- lists:seq(1, 5000)],
    ?assertEqual(killed, down(Ref, Pid))
end).

private_callback_diagnostics_test() ->
    lists:foreach(fun(Kind) ->
        Secret = private_marker(),
        with_worker(fun(Doc, Pid, I) ->
            assert_private_failure(Secret, Pid, fun() ->
                case Kind of
                    event ->
                        ?assertException(exit, _, zev_live_document:event(Doc, ~"test", I, 1,
                            ~"crash", #{~"value" => Secret}));
                    invalid_utf8 -> Pid ! {replace, <<Secret/binary, 255>>}
                end
            end)
        end)
    end, [event, invalid_utf8]).

private_startup_diagnostics_test() ->
    lists:foreach(fun(Kind) ->
        Secret = private_marker(),
        with_document(?MODULE, {Kind, Secret}, fun(_Doc, Tag) ->
            Pid = mounted(Tag),
            assert_private_failure(Secret, Pid, fun() -> Pid ! proceed end)
        end)
    end, [mount_crash, mount_invalid, render_crash]).

assert_private_failure(Secret, Pid, Fail) ->
    Config = #{level => error, config => #{observer => self()}},
    ok = logger:add_handler(zev_live_test_capture, ?MODULE, Config),
    try
        Ref = monitor(process, Pid),
        Fail(),
        assert_private(Secret, down(Ref, Pid)),
        assert_private(Secret, captured_logs([]))
    after logger:remove_handler(zev_live_test_capture) end.

log(Event, #{config := #{observer := Observer}}) -> Observer ! {captured_log, Event}, ok.
captured_logs(Acc) ->
    receive {captured_log, Event} -> captured_logs([Event | Acc])
    after 40 -> ?assertNotEqual([], Acc), Acc
    end.
private_marker() -> <<"PRIVATE_", (binary:encode_hex(crypto:strong_rand_bytes(12)))/binary>>.
assert_private(Secret, Term) -> ?assertEqual(nomatch, binary:match(term_to_binary(Term), Secret)).

mount(#{observer := Observer, behavior := Behavior, tag := Tag}) ->
    Observer ! {mounted, Tag, self()},
    case Behavior of
        normal -> {ok, {Observer, ~"initial"}};
        _ ->
            receive proceed -> ok end,
            case Behavior of
                {mount_crash, Secret} -> error({private_mount_error, Secret});
                {mount_invalid, Secret} -> {invalid_result, Secret};
                {render_crash, _} -> {ok, Behavior}
            end
    end.

handle_event(~"crash", Fields, _) -> error({private_event_error, Fields});
handle_event(~"block", _, State) -> receive resume -> {ok, State} end;
handle_event(Name, _, {Observer, _}) ->
    timer:sleep(delay(Name)),
    {ok, {Observer, Name}}.

handle_info(block, {Observer, _} = State) ->
    Observer ! {blocked, self()},
    receive resume -> {ok, State} end;
handle_info({replace, Value}, {Observer, _}) -> {ok, {Observer, Value}};
handle_info(_, State) -> {ok, State}.

render({render_crash, Secret}) -> error({private_render_error, Secret});
render({_, Value}) -> timer:sleep(delay(Value)), binary_to_list(Value).
delay(~"quick") -> 10;
delay(~"slow") -> 150;
delay(_) -> 0.

with_worker(Fun) ->
    with_document(?MODULE, normal, fun(Doc, Tag) ->
        Pid = mounted(Tag),
        #{instance := Instance, html := ~"initial"} = ready(Doc),
        Fun(Doc, Pid, Instance)
    end).

with_document(Module, Behavior, Fun) ->
    {ok, _} = application:ensure_all_started(zev_live),
    Tag = make_ref(),
    Spec = #{module => Module, authorize => fun(_) -> true end},
    Args = #{components => #{~"test" => Spec}, authorize => fun() -> true end,
        context => #{observer => self(), behavior => Behavior, tag => Tag}, topic => live_tests},
    {ok, Doc} = zev_live_document:start_link(self(), Args),
    try Fun(Doc, Tag)
    after gen_server:stop(Doc) end.

mounted(Tag) -> receive {mounted, Tag, Pid} -> Pid after 1000 -> error(no_mount) end.
event(Doc, I, Seq, Name) -> zev_live_document:event(Doc, ~"test", I, Seq, Name, #{}).
view(Doc) ->
    #{regions := #{~"test" := View}} = zev_live_document:snapshot(Doc),
    View.
ready(Doc) -> ready(Doc, 100).
ready(_, 0) -> error(mount_timeout);
ready(Doc, N) ->
    case view(Doc) of
        #{pending := true} -> timer:sleep(5), ready(Doc, N - 1);
        View -> View
    end.
down(Ref, Pid) ->
    receive {'DOWN', Ref, process, Pid, Reason} -> Reason
    after 1500 -> error(worker_did_not_stop) end.
