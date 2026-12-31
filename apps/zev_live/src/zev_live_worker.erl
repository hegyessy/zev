-module(zev_live_worker).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([start_monitor/2, preview/4, event/4, inputs_changed/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, terminate/2, format_status/1]).

start_monitor(Owner, Args) -> gen_server:start_monitor(?MODULE, {Owner, Args}, []).
inputs_changed(Pid) -> gen_server:cast(Pid, inputs_changed).

event(Pid, Seq, Name, Fields) ->
    Timeout = maps:get(callback_timeout_ms, zev_live_config:limits()) + 1000,
    gen_server:call(Pid, {event, Seq, Name, Fields}, Timeout).

%% A disconnected render has no subscription or registry lifetime. Isolate
%% it even from an exit(self(), kill) in application code.
preview(Id, #{module := Module, authorize := Authorize}, Ctx, Limits) ->
    Render = fun() ->
        process_flag(sensitive, true),
        %% The deadline must survive an HTTP caller disappearing mid-preview.
        {ok, Timer} = timer:kill_after(maps:get(callback_timeout_ms, Limits)),
        State = #{id => Id, module => Module, context => Ctx, limits => Limits,
            authorize => fun() -> Authorize(Ctx) end},
        try mount(State, false) of
            #{denied := true} -> denied;
            #{html := Html} -> {ok, Html}
        catch _:_ -> failed
        after timer:cancel(Timer) end
    end,
    Ref = make_ref(),
    {Pid, Mon} = spawn_opt(fun() -> exit({Ref, Render()}) end, [monitor, {max_heap_size, heap_limit(Limits)}]),
    receive
        {'DOWN', Mon, process, Pid, {Ref, Result}} -> Result;
        {'DOWN', Mon, process, Pid, _} -> failed
    end.

heap_limit(Limits) ->
    #{size => maps:get(max_heap_words, Limits), kill => true, error_logger => false}.

init({Owner, Args}) ->
    process_flag(sensitive, true),
    Limits = zev_live_config:limits(),
    process_flag(max_heap_size, heap_limit(Limits)),
    Watch = spawn_link(fun() -> watchdog(undefined, undefined, Limits) end),
    Watch ! {worker, self(), Owner},
    State = Args#{owner => Owner, monitor => monitor(process, Owner),
        limits => Limits, watch => Watch, ack => 0, inputs => #{}},
    {ok, schedule(State), {continue, mount}}.

schedule(State) -> State#{check => erlang:start_timer(1000, self(), check)}.

handle_continue(mount, State) ->
    operation(State, fun() -> {noreply, mount(State, true)} end).

mount(#{id := Id, module := Module, context := Ctx} = State, Connected) ->
    Live = #{connected => Connected, region => Id},
    case guarded(State, fun() -> Module:mount(Ctx#{live => Live}) end) of
        {ok, Data} when map_get(has_inputs, State) -> inputs(State, Data);
        Result -> complete(State, Result)
    end.

handle_call({event, Seq, Name, Fields}, _, #{ack := Ack, module := Module, data := Data} = State)
        when Seq =:= Ack + 1 ->
    case erlang:function_exported(Module, handle_event, 3) of
        false -> {reply, read_only, State};
        true ->
            operation(State, fun() ->
                case guarded(State, fun() -> Module:handle_event(Name, Fields, Data) end) of
                    %% Acknowledge once without putting a destination in any snapshot.
                    {replace, _} = Reply -> {reply, Reply, State#{ack => Seq}};
                    Result ->
                        case complete(State, Result) of
                            #{denied := true} = Next -> {reply, denied, Next};
                            Next -> {reply, ok, Next#{ack => Seq}}
                        end
                end
            end)
    end;
handle_call({event, _, _, _}, _, State) -> {reply, out_of_order, State}.

handle_cast(inputs_changed, #{has_inputs := true, data := Data} = State) ->
    operation(State, fun() -> {noreply, inputs(State, Data)} end);
handle_cast(_, State) -> {noreply, State}.

%% A replacement reads current inputs after mounting, before its first render.
%% Check access for each callback and render the batch once.
inputs(#{id := Id, owner := Owner, inputs := Previous, module := Module} = State, Data) ->
    case zev_live_document:inputs(Owner, Id) of
        stop -> State#{denied => true};
        {ok, Current} ->
            Changes = [{input, Name, Value} || Name := Value <- Current,
                maps:get(Name, Previous, none) =/= Value],
            Result = lists:foldl(fun
                (Message, {ok, Acc}) -> guarded(State, fun() -> Module:handle_info(Message, Acc) end);
                (_, Error) -> Error
            end, {ok, Data}, Changes),
            complete(State#{inputs := Current}, Result)
    end.

handle_info({'DOWN', Ref, process, _, _}, #{monitor := Ref} = State) -> {stop, normal, State};
handle_info({timeout, Ref, check}, #{check := Ref} = State) ->
    operation(State, fun() ->
        case allowed(State) of
            true -> {noreply, schedule(State)};
            false -> {noreply, State#{denied => true}}
        end
    end);
handle_info(Message, #{module := Module, data := Data} = State) ->
    case erlang:function_exported(Module, handle_info, 2) of
        false -> {noreply, State};
        true -> operation(State, fun() ->
            {noreply, update(State, fun() -> Module:handle_info(Message, Data) end)}
        end)
    end.

update(State, Callback) -> complete(State, guarded(State, Callback)).

complete(State, denied) -> State#{denied => true};
complete(#{data := Data} = State, {ok, Data}) -> State;
complete(State, {ok, Data}) -> render(State, Data);
complete(_, _) -> error(live_callback_failed, []).

render(#{module := Module, limits := Limits} = State, Data) ->
    case guarded(State, fun() ->
        zev_live_rows:collect(
            fun() -> zev_metrics:time(render_us, fun() -> Module:render(Data) end) end,
            maps:get(row_cache, State, #{}), maps:get(render_bytes, Limits))
    end) of
        denied -> State#{denied => true};
        {Html, Cache, Index} ->
            outputs(State#{data => Data, html => Html, row_cache => Cache, row_index => Index})
    end.

outputs(#{output_keys := [_ | _] = Keys, module := Module, data := Data, limits := Limits} = State) ->
    case guarded(State, fun() ->
        Values = maps:with(Keys, Module:outputs(Data)),
        true = erlang:external_size(Values) =< maps:get(output_bytes, Limits),
        Values
    end) of
        denied -> State#{denied => true};
        Values -> State#{outputs => Values}
    end;
outputs(State) -> State#{outputs => #{}}.

allowed(#{denied := true}) -> false;
allowed(#{authorize := Authorize}) ->
    try Authorize() =:= true catch _:_ -> false end.
operation(#{watch := Watch, limits := #{callback_timeout_ms := Timeout}} = State, Fun) ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    Watch ! {busy, Deadline},
    try
        Result = Fun(),
        %% Do not acknowledge an operation that finishes after its budget while
        %% the watchdog is waiting for its next scheduling turn.
        case erlang:monotonic_time(millisecond) < Deadline of
            true -> finish(State, Result);
            false -> exit(self(), kill)
        end
    after Watch ! idle end.
guarded(State, Fun) ->
    try
        case allowed(State) of
            false -> denied;
            true ->
                Result = Fun(),
                case allowed(State) of true -> Result; false -> denied end
        end
    catch _:_ -> error(live_callback_failed, []) end.
%% Publish only completed operations. The document accepts one view from
%% this worker at a time, including the acknowledgement of a no-op event.
finish(State, {noreply, Next} = Result) ->
    case notify(State, Next) of
        ok -> Result;
        stop -> {stop, normal, Next}
    end;
finish(State, {reply, Reply, Next} = Result) ->
    case notify(State, Next) of
        ok -> Result;
        stop when element(1, Reply) =:= replace -> {stop, normal, out_of_order, Next};
        stop -> {stop, normal, Reply, Next}
    end.
notify(#{owner := Owner, id := Id}, #{denied := true}) ->
    zev_live_document:publish(Owner, Id, denied);
notify(#{html := Html, ack := Ack, outputs := O}, #{html := Html, ack := Ack, outputs := O}) -> ok;
notify(#{owner := Owner, id := Id}, #{html := Html, ack := Ack, outputs := O, row_index := Index}) ->
    View = #{html => Html, ack => Ack},
    Public = case Index of undefined -> View; _ -> View#{row_index => Index} end,
    zev_live_document:publish(Owner, Id, {Public, O}).

terminate(_, #{watch := Watch}) -> Watch ! stop, ok.
format_status(Status) -> Status#{state => redacted, message => redacted, reason => redacted}.

%% One deadline covers a callback and its render. Check queue pressure even
%% while a continuous stream of short operations keeps the watchdog busy.
watchdog(undefined, _, Limits) ->
    receive {worker, Pid, Owner} ->
        monitor(process, Pid),
        monitor(process, Owner),
        watchdog(Pid, undefined, Limits)
    end;
watchdog(Pid, Deadline, #{max_queue := MaxQueue} = Limits) ->
    TooMany = case process_info(Pid, message_queue_len) of
        {message_queue_len, N} -> N > MaxQueue;
        undefined -> false
    end,
    case TooMany of
        true -> exit(Pid, kill);
        false ->
            Wait = case Deadline of
                undefined -> 100;
                _ -> max(0, min(100, Deadline - erlang:monotonic_time(millisecond)))
            end,
            %% Drain completed operations before acting on an elapsed deadline.
            %% The worker checks its own completion time, so a queued idle is
            %% authoritative even if this watchdog was not scheduled promptly.
            receive
                {busy, Until} -> watchdog(Pid, Until, Limits);
                idle -> watchdog(Pid, undefined, Limits);
                stop -> ok;
                {'DOWN', _, process, Pid, _} -> ok;
                {'DOWN', _, process, _, _} -> exit(Pid, kill)
            after Wait ->
                case Deadline =/= undefined andalso erlang:monotonic_time(millisecond) >= Deadline of
                    true -> exit(Pid, kill);
                    false -> watchdog(Pid, Deadline, Limits)
                end
            end
    end.
