%% One supervised owner per service. Retain exact totals and a small rolling
%% sample. Delay notifications only, never the actual ingestion of a reading.
-module(pulse_feed).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/3, record/2, read/1, topics/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link(Source, Window, Demo) ->
    gen_server:start_link({local, name(Source)}, ?MODULE, {Source, Window, Demo}, []).

name(edge) -> pulse_edge;
name(api) -> pulse_api;
name(jobs) -> pulse_jobs;
name(Bench) -> Bench.

record(Source, Value) when is_integer(Value), Value >= 0, Value =< 2000 ->
    gen_server:call(name(Source), {record, Value}).

read(Source) -> gen_server:call(name(Source), read).

topics(Sources) -> [{pulse, S} || S <- Sources].

init({Source, Window, Demo}) ->
    Initial = #{count => 0, latest => 0, sum => 0, samples => []},
    Seed = case Demo of
        true ->
            erlang:send_after(400, self(), tick),
            lists:foldl(fun(_, View) -> simulate(Source, View) end, Initial, lists:seq(1, 48));
        false -> Initial
    end,
    %% Existing subscribers also need to see a reset after a service restart.
    ok = zev_events:publish({pulse, Source}),
    {ok, #{source => Source, batch => zev_batch:new(Window), view => Seed}}.

handle_call(read, _, #{view := View} = State) -> {reply, View, State};
handle_call({record, Value}, _, #{view := View} = State) ->
    {reply, ok, notify(State#{view := add(Value, View)})}.

handle_cast(_, State) -> {noreply, State}.

handle_info(tick, #{source := Source, view := View} = State) ->
    erlang:send_after(400, self(), tick),
    {noreply, notify(State#{view := simulate(Source, View)})};
handle_info(Message, #{batch := Batch} = State) ->
    {noreply, announce(zev_batch:handle_info(Message, Batch), State)}.

notify(#{batch := Batch} = State) ->
    announce(zev_batch:mark(Batch), State).

announce({wait, Batch}, State) -> State#{batch := Batch};
announce({flush, Batch}, #{source := Source} = State) ->
    ok = zev_events:publish({pulse, Source}),
    State#{batch := Batch}.

add(Value, #{count := N, sum := Sum, samples := Recent}) ->
    #{count => N + 1, latest => Value, sum => Sum + Value,
      samples => [Value | lists:sublist(Recent, 47)]}.

simulate(Source, #{count := N} = View) ->
    {Base, Rate} = case Source of
        edge -> {36, 0.26};
        api -> {104, 0.38};
        jobs -> {210, 0.18}
    end,
    add(round(Base * (0.9 + 0.34 * math:sin(N * Rate) + rand:uniform() * 0.32)), View).
