%% Streaming begins only after the complete ordinary middleware chain returns.
-module(zev_cowboy_sse).
-moduledoc false.
-compile(warn_missing_doc).
-export([start/3, info/3, terminate/3]).
-ifdef(TEST).
-export([watch/5]).
-endif.

start(#{stream := Stream, headers := Headers}, Req0, Env) ->
    process_flag(sensitive, true),
    %% A hard deadline also interrupts a stuck application snapshot or writer.
    Duration = maps:get(max_duration_ms, Stream),
    State0 = Stream#{lifetime => erlang:send_after(Duration, self(), stream_expired),
        watchdog => watchdog(Duration, maps:get(work_timeout_ms, Stream, 5000))},
    Prepared = try
        {ok, Flag, Hub} = zev_events:subscribe(maps:get(topics, Stream)),
        Ref = monitor(process, Hub),
        %% Subscribe BEFORE reading state, so a concurrent save is never lost.
        State = State0#{flag => Flag, hub => Ref},
        case snapshot(State) of
            {frame, Frame0} -> {ok, Frame0, State};
            Other -> Other
        end
    catch _:_ -> error end,
    case Prepared of
        {ok, Frame, Initial} ->
            %% Existing 15s transport idle timeout is inappropriate for a stream.
            %% Bound its lifetime separately; ordinary requests keep their limit.
            cowboy_req:cast({set_options, #{idle_timeout => Duration + 10000}}, Req0),
            Req = cowboy_req:stream_reply(200, Headers, Req0),
            send([<<"retry: 1000\n\n">>, Frame], nofin, Req, Initial),
            maps:get(watchdog, Initial) ! streaming,
            Timer = heartbeat(Initial),
            cowboy_loop:upgrade(Req, Env, ?MODULE, Initial#{last => Frame, timer => Timer});
        {terminal, Frame} ->
            %% Even a denial before the initial snapshot must reach the client,
            %% so it can remove any protected content already rendered by SSR.
            try
                Req = cowboy_req:stream_reply(200, Headers, Req0),
                send(Frame, fin, Req, State0),
                {stop, Req}
            after cleanup(State0) end;
        Failure ->
            cleanup(State0),
            Status = case Failure of {error, capacity} -> 429; _ -> 503 end,
            {stop, cowboy_req:reply(Status, Headers#{<<"cache-control">> => <<"no-store">>,
                <<"content-type">> => <<"text/plain; charset=utf-8">>},
                <<"Stream unavailable">>, Req0)}
    end.

info(stream_expired, Req, State) -> {stop, Req, State};
info(zev_events_changed, Req, #{flag := Flag} = State) ->
    %% Clear BEFORE reading; changes during rendering schedule another refresh.
    zev_events:acknowledge(Flag),
    refresh(Req, State, false);
info(heartbeat, Req, State) -> refresh(Req, State#{timer => heartbeat(State)}, true);
info({'DOWN', Ref, process, _, _}, Req, #{hub := Ref} = State) -> {stop, Req, State};
info(_, Req, State) -> {ok, Req, State}.

refresh(Req, State, Ping) ->
    case snapshot(State) of
        {frame, Frame} ->
            case Frame =:= maps:get(last, State) of
                false -> send(Frame, nofin, Req, State);
                true when Ping -> send(<<": ping\n\n">>, nofin, Req, State);
                true -> ok
            end,
            {ok, Req, State#{last => Frame}};
        {terminal, Frame} ->
            send(Frame, fin, Req, State),
            {stop, Req, State};
        close -> {stop, Req, State}
    end.
snapshot(#{snapshot := Snapshot, authorize := Authorize, max_event_bytes := Limit, watchdog := Watchdog} = State) ->
    work(Watchdog, fun() ->
        try
            case Authorize() of
                false -> unauthorized(State);
                true ->
                    Result = case Snapshot() of
                        close -> close;
                        {error, capacity} when not is_map_key(last, State) -> {error, capacity};
                        {error, capacity} -> close;
                        Event -> try {frame, zev_sse:encode(Event, Limit)} catch _:_ -> close end
                    end,
                    %% The second check keeps back a frame read while access was
                    %% ending. A frame the client already holds is not sent again,
                    %% so an unchanged stream authorizes once for each refresh.
                    case Result =:= {frame, maps:get(last, State, none)} orelse Authorize() of
                        true -> Result;
                        false -> unauthorized(State)
                    end
            end
        catch _:_ -> close end
    end).
unauthorized(#{unauthorized := Event, max_event_bytes := Limit}) ->
    {terminal, zev_sse:encode(Event, Limit)};
unauthorized(_) -> close.
heartbeat(#{heartbeat_ms := Ms}) -> erlang:send_after(Ms, self(), heartbeat).
send(Frame, IsFin, Req, #{watchdog := Watchdog}) ->
    %% Cowboy's flow-control acknowledgement does not imply browser receipt.
    work(Watchdog, fun() ->
        zev_metrics:time(sse_write_us, fun() -> cowboy_req:stream_body(Frame, IsFin, Req) end)
    end),
    zev_metrics:add(sse_bytes, iolist_size(Frame)).
work(Watchdog, Fun) ->
    Ref = make_ref(),
    Watchdog ! {busy, Ref},
    try Fun() after Watchdog ! {idle, Ref} end.
watchdog(Duration, Timeout) ->
    Owner = self(),
    spawn(fun() ->
        Ref = monitor(process, Owner),
        Deadline = erlang:monotonic_time(millisecond) + Duration + Timeout,
        watch(Owner, Ref, Deadline, none, Timeout)
    end).
watch(Owner, Monitor, Deadline, Work, Timeout) ->
    Now = erlang:monotonic_time(millisecond),
    End = case Work of none -> Deadline; {_, Until} -> min(Deadline, Until) end,
    %% Lifetime is unconditional, but a queued completion must clear its work
    %% deadline even if the watchdog was scheduled after that deadline elapsed.
    case Deadline > Now of
        false -> exit(Owner, kill);
        true -> receive
            {'DOWN', Monitor, process, Owner, _} -> ok;
            stop -> ok;
            streaming ->
                %% An abrupt close can skip terminate/3. Count both ends in
                %% the watchdog once the owner reports its initial write.
                zev_metrics:add(sse_syncs, 1),
                watch(Owner, Monitor, Deadline, Work, Timeout),
                zev_metrics:add(sse_disconnects, 1);
            {busy, Ref} -> watch(Owner, Monitor, Deadline, {Ref, erlang:monotonic_time(millisecond) + Timeout}, Timeout);
            {idle, Ref} when element(1, Work) =:= Ref -> watch(Owner, Monitor, Deadline, none, Timeout)
        after max(0, End - Now) -> exit(Owner, kill)
        end
    end.
terminate(_, _, State) -> cleanup(State).
cleanup(State) ->
    maps:foreach(fun(_, Timer) -> erlang:cancel_timer(Timer) end,
        maps:with([timer, lifetime], State)),
    maps:get(watchdog, State) ! stop,
    ok.
