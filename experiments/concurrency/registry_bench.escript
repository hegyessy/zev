#!/usr/bin/env escript
%% After rebar3 compile, run from the checkout. Pass a directory containing
%% zev_live_registry.beam to substitute that module alone for comparison.
-mode(compile).
-export([mount/1, render/1]).

main(Args) ->
    ok = code:add_pathsa(filelib:wildcard("_build/default/lib/*/ebin")),
    case Args of
        [] -> ok;
        [Dir] ->
            {module, zev_live_registry} = code:load_abs(filename:join(Dir, "zev_live_registry"))
    end,
    ok = logger:set_primary_config(level, warning),
    io:format("# ~s~n# ~s~n", [erlang:system_info(system_version), code:which(zev_live_registry)]),
    io:format("tabs,trial,bursts,registry_reductions_per_call,lookups_per_s,lookup_p50_us,lookup_p99_us,reconnect_p99_us~n"),
    lists:foreach(fun run/1, [16, 256, 1024]).

run(N) ->
    application:set_env(zev_live, limits, #{max_connections => max(256, N)}),
    {ok, _} = application:ensure_all_started(zev_live),
    Parent = self(),
    Tabs = [spawn_link(fun() -> start(Parent, I) end) || I <- lists:seq(1, N)],
    wait(N),
    Bursts = max(2, 512 div N),
    trial(Tabs, Bursts, warmup),
    lists:foreach(fun(I) -> trial(Tabs, Bursts, I) end, lists:seq(1, 5)),
    Registry = whereis(zev_live_registry),
    true = erlang:garbage_collect(Registry),
    {memory, Bytes} = process_info(Registry, memory),
    io:format("# ~B tabs, registry process after GC: ~B bytes~n", [N, Bytes]),
    [Pid ! stop || Pid <- Tabs],
    [receive {stopped, Doc} -> retired(Doc) after 5000 -> error(stop_timeout) end || _ <- Tabs],
    ok = application:stop(zev_live).

%% Four tabs per session. Odd tabs reconnect, even tabs make two sequential
%% lookups. Time from releasing all callers to collecting the last response.
trial(Tabs, Bursts, I) ->
    N = length(Tabs),
    R = reductions(),
    Results = [burst(Tabs) || _ <- lists:seq(1, Bursts)],
    Calls = 2 * N * Bursts,
    Reductions = (reductions() - R) / Calls,
    Time = lists:sum([Us || {Us, _} <- Results]),
    Samples = lists:append([S || {_, S} <- Results]),
    Lookups = lists:sort(lists:append([L || {lookup, L} <- Samples])),
    Reconnects = lists:sort([T || {reconnect, T} <- Samples]),
    case I of
        warmup -> ok;
        _ -> io:format("~B,~B,~B,~.1f,~B,~B,~B,~B~n", [N, I, Bursts, Reductions,
            round(length(Lookups) * 1000000 / Time), percentile(50, Lookups),
            percentile(99, Lookups), percentile(99, Reconnects)])
    end.

percentile(P, Times) -> lists:nth(ceil(length(Times) * P / 100), Times).

reductions() ->
    {reductions, N} = process_info(whereis(zev_live_registry), reductions),
    N.

burst(Tabs) ->
    Result = timer:tc(fun() ->
        [Pid ! go || Pid <- Tabs],
        [receive {done, Sample} -> Sample after 5000 -> error(burst_timeout) end || _ <- Tabs]
    end),
    wait(length(Tabs)),
    Result.

wait(0) -> ok;
wait(N) -> receive ready -> wait(N - 1) after 5000 -> error(tab_timeout) end.

start(Parent, I) ->
    Session = integer_to_binary((I - 1) div 4),
    Tab = {integer_to_binary(I), Session},
    loop(Parent, I rem 2, Tab, connect(Tab)).

loop(Parent, Role, Tab, {Id, Doc} = Connection) ->
    mounted(Doc),
    Parent ! ready,
    receive
        go when Role =:= 1 ->
            {Time, Next} = timer:tc(fun() -> connect(Tab) end),
            Parent ! {done, {reconnect, Time}},
            retired(Doc),
            loop(Parent, Role, Tab, Next);
        go ->
            {_, Binding} = Tab,
            Times = [begin
                {Time, {ok, Doc}} = timer:tc(zev_live_registry, lookup, [Id, Binding]),
                Time
            end || _ <- [first, second]],
            Parent ! {done, {lookup, Times}},
            loop(Parent, Role, Tab, Connection);
        stop -> Parent ! {stopped, Doc}
    end.

connect({Document, Session}) ->
    ok = zev_live_registry:available(Document, Session, Session),
    Id = binary:encode_hex(crypto:strong_rand_bytes(32)),
    Args = #{components => #{~"main" => #{module => ?MODULE, authorize => fun(_) -> true end}},
        context => #{}, authorize => fun() -> true end, session => Session, topic => {zev_live, Id}},
    {ok, Doc} = zev_live_registry:attach(Id, Document, Session, self(), Args),
    {Id, Doc}.

mounted(Doc) ->
    #{regions := #{~"main" := Region}} = zev_live_document:snapshot(Doc),
    case Region of
        #{html := ~"ready"} -> ok;
        #{pending := true} -> timer:sleep(1), mounted(Doc)
    end.

retired(Doc) ->
    Ref = monitor(process, Doc),
    receive {'DOWN', Ref, process, Doc, _} -> ok after 5000 -> error(stale_document) end.

mount(_) -> {ok, ~"ready"}.
render(Text) -> Text.
