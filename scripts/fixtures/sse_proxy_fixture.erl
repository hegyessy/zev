%% Synthetic, loopback-only load fixture. Never installed in applications/releases.
-module(sse_proxy_fixture).
-moduledoc false.
-behaviour(zev_app).
-export([start/2, routes/0, events/1, mutate/1, metrics/1, ping/1, browser/1,
    reload/1, drain/1, resume/1, restart/1]).

start(Port, Work) ->
    _ = ets:new(?MODULE, [named_table, public, {read_concurrency, true}]),
    true = ets:insert(?MODULE, [{version, 0}, {draining, false}, {reloads, 0},
        {restarts, 0}, {owner, self()}, {work, Work}]),
    Static = filename:join(Work, "static"),
    ok = filelib:ensure_dir(filename:join(Static, "reload.bin")),
    {ok, _} = application:ensure_all_started(crypto),
    ok = file:write_file(filename:join(Static, "reload.bin"), crypto:strong_rand_bytes(2097152)),
    Options = #{ip => {127,0,0,1}, port => Port,
        max_connections => 4096, views => false, request_log => false, startup_log => false,
        static => #{directory => Static, public_directory => filename:join(Work, "public")}},
    {ok, _} = zev:start(?MODULE, Options),
    BoundPort = zev:port(?MODULE),
    io:format("SSE_PROXY_READY ~B~n", [BoundPort]),
    %% This process owns the synthetic state independently of the real site.
    %% Reuse its assigned port, rather than asking the OS for another port 0.
    owner(Options#{port => BoundPort}).

owner(Options) ->
    receive
        restart ->
            ok = zev:stop(?MODULE),
            {ok, _} = zev:start(?MODULE, Options),
            Generation = ets:update_counter(?MODULE, restarts, 1),
            true = ets:delete(?MODULE, restart_pending),
            io:format("SSE_PROXY_RESTARTED ~B~n", [Generation]),
            owner(Options);
        stop -> zev:stop(?MODULE)
    end.

routes() ->
    [{get, ~"/events/:index", fun events/1},
     {post, ~"/events/:index", fun events/1},
     {post, ~"/mutate", fun mutate/1},
     {get, ~"/metrics", fun metrics/1},
     {get, ~"/ping", fun ping/1},
     {get, ~"/browser", fun browser/1},
     {post, ~"/reload", fun reload/1},
     {post, ~"/restart", fun restart/1},
     {post, ~"/drain", fun drain/1},
     {post, ~"/resume", fun resume/1}].

events(Ctx) ->
    case value(draining) of
        true -> unavailable();
        false ->
            try
                {ok, Query} = zev_http:query(Ctx),
                Count = number(maps:get(~"topics", Query, ~"1"), 1, 1024),
                Index = number(zev_http:param(~"index", Ctx), 0, 1000000),
                Topics = case maps:get(~"all", Query, ~"0") of
                    ~"1" -> [topic(N) || N <- lists:seq(0, 15)];
                    ~"0" -> [topic(Index rem Count)]
                end,
                Large = maps:get(~"large", Query, ~"0") =:= ~"1",
                Duration = number(maps:get(~"duration_ms", Query, ~"300000"), 1, 300000),
                Heartbeat = number(maps:get(~"heartbeat_ms", Query, ~"10000"), 1, 10000),
                Timeout = number(maps:get(~"work_timeout_ms", Query, ~"5000"), 1, 300000),
                zev_sse:response(Topics, fun() -> snapshot(Large) end,
                    #{max_duration_ms => Duration, heartbeat_ms => Heartbeat,
                      work_timeout_ms => Timeout})
            catch error:_ -> zev_http:text(400, ~"Invalid synthetic stream options") end
    end.

snapshot(Large) ->
    Version = value(version),
    Data = case Large of
        false -> #{version => Version};
        true -> #{version => Version, padding => binary:copy(~"x", 60000)}
    end,
    #{id => integer_to_binary(Version), event => ~"state", data => json:encode(Data)}.

mutate(Ctx) ->
    case zev_http:json_body(Ctx) of
        {ok, #{~"version" := Version, ~"topics" := Topics}}
                when is_integer(Version), Version >= 0, is_integer(Topics), Topics >= 1, Topics =< 1024 ->
            %% Commit first; invalidations carry no state or replay promises.
            true = ets:insert(?MODULE, {version, Version}),
            lists:foreach(fun(N) -> ok = zev_events:publish(topic(N)) end, lists:seq(0, Topics - 1)),
            zev_http:json(#{version => Version, topics => Topics});
        _ -> zev_http:text(400, ~"Expected synthetic version and topics")
    end.

metrics(_) ->
    Subscribers = case ets:whereis(zev_events) of
        undefined -> [];
        _ -> [Pid || {Pid, _} <- ets:tab2list(zev_events)]
    end,
    RequestMemory = [info(Pid, memory) || Pid <- Subscribers],
    Queues = [info(Pid, message_queue_len) || Pid <- Subscribers],
    Watchdogs = length([Pid || Pid <- processes(),
        process_info(Pid, current_function) =:= {current_function, {zev_cowboy_sse, watch, 5}}]),
    zev_http:json(#{otp => list_to_binary(erlang:system_info(otp_release)),
        erts => list_to_binary(erlang:system_info(version)),
        schedulers => erlang:system_info(schedulers_online),
        subscribers => length(Subscribers), notifier_queue => info(whereis(zev_events), message_queue_len),
        request_memory_bytes => lists:sum(RequestMemory), request_queue_max => lists:max([0 | Queues]),
        watchdogs => Watchdogs, process_count => erlang:system_info(process_count),
        memory_total_bytes => erlang:memory(total), port_count => erlang:system_info(port_count),
        ranch_connections => length(ranch:procs({zev, ?MODULE}, connections)),
        notifier_limit => 1024, listener_limit => 4096, version => value(version),
        draining => value(draining), reloads => value(reloads), restarts => value(restarts),
        restarting => ets:member(?MODULE, restart_pending)}).

ping(Ctx) ->
    case value(draining) of
        true -> unavailable();
        false ->
            case zev_http:query(Ctx) of
                {ok, #{~"large" := ~"1"}} -> zev_http:text(binary:copy(~"ordinary proxy response\n", 256));
                {ok, _} -> zev_http:text(~"pong");
                _ -> zev_http:text(400, ~"Invalid synthetic ping options")
            end
    end.

browser(_) -> zev_http:html(~"<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>Synthetic SSE proxy probe</title></head><body><h1>Synthetic SSE proxy probe</h1></body></html>").

reload(_) ->
    Path = filename:join([value(work), "static", "reload.bin"]),
    Generation = ets:update_counter(?MODULE, reloads, 1),
    {ok, <<_:64, Rest/binary>>} = file:read_file(Path),
    ok = file:write_file(Path, <<Generation:64, Rest/binary>>),
    Started = erlang:monotonic_time(microsecond),
    Result = zev:reload_resources(?MODULE),
    Elapsed = erlang:monotonic_time(microsecond) - Started,
    zev_http:json(#{ok => Result =:= ok, elapsed_us => Elapsed,
        generation => Generation, prepared_asset_bytes => 2097152}).

drain(_) -> true = ets:insert(?MODULE, {draining, true}), zev_http:json(#{draining => true}).
resume(_) -> true = ets:insert(?MODULE, {draining, false}), zev_http:json(#{draining => false}).
restart(_) ->
    case ets:insert_new(?MODULE, {restart_pending, true}) of
        true ->
            %% Give the acknowledgement an ordinary response path before the
            %% owner stops this site's listener and its existing SSE requests.
            _ = erlang:send_after(100, value(owner), restart),
            zev_http:json(#{restart_queued => true, delay_ms => 100, restarts => value(restarts)});
        false -> zev_http:json(409, #{restart_queued => false})
    end.
unavailable() -> zev_http:header(~"retry-after", ~"1", zev_http:text(503, ~"Synthetic drain in progress")).
value(Key) -> ets:lookup_element(?MODULE, Key, 2).
topic(Index) -> {?MODULE, Index}.
number(Binary, Min, Max) ->
    Value = binary_to_integer(Binary),
    true = Value >= Min andalso Value =< Max,
    Value.
info(undefined, _) -> 0;
info(Pid, Key) ->
    case process_info(Pid, Key) of {Key, Value} -> Value; undefined -> 0 end.
