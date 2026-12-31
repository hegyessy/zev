%% One stream, with separately scheduled components. Workers publish their
%% latest bounded render here. Never call a worker or application code from
%% this loop: a slow callback must not hold up snapshots or sibling events.
-module(zev_live_document).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([start_link/2, snapshot/1, event/6, remount/3, revoke/3, publish/3, inputs/2]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).

start_link(Owner, Args) -> gen_server:start_link(?MODULE, {Owner, Args}, []).
snapshot(Pid) -> gen_server:call(Pid, snapshot).
publish(Pid, Id, View) -> gen_server:call(Pid, {publish, Id, View}).
inputs(Pid, Id) -> gen_server:call(Pid, {inputs, Id}).
revoke(Pid, Id, Instance) -> gen_server:call(Pid, {revoke, Id, Instance}).
remount(Pid, Id, Instance) -> gen_server:call(Pid, {remount, Id, Instance}).

event(Pid, Id, Instance, Seq, Name, Fields) ->
    case gen_server:call(Pid, {resolve, Id, Instance}) of
        {ok, Worker} -> zev_live_worker:event(Worker, Seq, Name, Fields);
        Error -> Error
    end.

init({Owner, #{components := Components} = Args}) ->
    process_flag(sensitive, true),
    Limits = zev_live_config:limits(),
    Links = [{From, {Output, To, Name}} || To := Spec <- Components,
        Name := {From, Output} <- maps:get(inputs, Spec, #{}), is_map_key(From, Components)],
    Targets = maps:groups_from_list(fun({From, _}) -> From end, fun({_, Link}) -> Link end, Links),
    State = Args#{owner => monitor(process, Owner), workers => #{}, limits => Limits,
        targets => Targets, inputs => #{}, notified => #{},
        regions => #{}, version => 0},
    {ok, State, {continue, maps:keys(Components)}}.

handle_continue(Ids, State) ->
    {noreply, lists:foldl(fun start/2, State, Ids)}.

handle_call(snapshot, _, State) ->
    {reply, maps:with([version, regions], State), State};
handle_call({resolve, Id, Instance}, _, #{workers := Workers, regions := Regions} = State) ->
    Reply = case {maps:find(Id, Regions), maps:find(Id, Workers)} of
        {{ok, #{instance := Instance, html := _}}, {ok, {Pid, _}}} -> {ok, Pid};
        {{ok, #{ended := true}}, _} -> denied;
        {error, _} -> invalid_region;
        _ -> out_of_order
    end,
    {reply, Reply, State};
handle_call({publish, Id, View}, {Pid, _}, #{workers := Workers} = State) ->
    case maps:find(Id, Workers) of
        {ok, {Pid, _}} -> accept(Id, View, State);
        _ -> {reply, stop, State}
    end;
handle_call({inputs, Id}, {Pid, _}, #{workers := Workers, inputs := Inputs, notified := Notified} = State) ->
    case maps:find(Id, Workers) of
        {ok, {Pid, _}} ->
            {reply, {ok, maps:get(Id, Inputs, #{})}, State#{notified := maps:remove(Id, Notified)}};
        _ -> {reply, stop, State}
    end;
handle_call({Action, Id, Instance}, _, #{regions := Regions, workers := Workers} = State)
        when Action =:= remount; Action =:= revoke ->
    case {maps:find(Id, Regions), maps:find(Id, Workers)} of
        {{ok, #{instance := Instance}}, {ok, {Pid, _}}} ->
            exit(Pid, kill),
            Next = forget(Id, State),
            case Action of
                remount -> {reply, ok, restart(Id, Next)};
                revoke -> {reply, ok, terminal(Id, ended, Next)}
            end;
        {{ok, #{failed := true}}, _} -> {reply, out_of_order, State};
        {{ok, #{ended := true}}, _} -> {reply, denied, State};
        {error, _} -> {reply, invalid_region, State};
        %% A lost event response can race the worker's DOWN. A stale request
        %% must never retire the successor.
        _ -> {reply, ok, State}
    end.

handle_cast(_, State) -> {noreply, State}.
handle_info({'DOWN', Ref, process, _, _}, #{owner := Ref} = State) ->
    {stop, normal, State};
handle_info({'DOWN', Ref, process, Pid, _}, #{workers := Workers} = State) ->
    case [Id || {Id, Pair} <- maps:to_list(Workers), Pair =:= {Pid, Ref}] of
        [Id] -> {noreply, restart(Id, forget(Id, State))};
        [] -> {noreply, State}
    end;
handle_info(_, State) -> {noreply, State}.
format_status(Status) -> Status#{state => redacted, message => redacted, reason => redacted}.

start(Id, #{components := Components, workers := Workers, regions := Regions,
        targets := Targets, context := Ctx, authorize := Session} = State) ->
    #{module := Module, authorize := Authorize} = Spec = maps:get(Id, Components),
    Instance = maps:get(instance, maps:get(Id, Regions, #{}), 0) + 1,
    Guard = fun() -> Session() andalso Authorize(Ctx) =:= true end,
    Keys = lists:usort([Key || {Key, _, _} <- maps:get(Id, Targets, [])]),
    Args = #{id => Id, module => Module, context => Ctx, authorize => Guard,
        has_inputs => map_size(maps:get(inputs, Spec, #{})) > 0, output_keys => Keys},
    {ok, Pair} = zev_live_worker:start_monitor(self(), Args),
    update(Id, #{instance => Instance, ack => 0, pending => true},
        State#{workers := Workers#{Id => Pair}}).

%% A replacement must finish mounting before another restart is possible.
%% Time alone cannot distinguish recovery from repeated slow mount failures.
restart(Id, #{regions := Regions} = State) ->
    Now = erlang:monotonic_time(millisecond),
    Restarts = maps:get(restarts, State, #{}),
    View = maps:get(Id, Regions),
    case maps:find(Id, Restarts) of
        {ok, Last} when is_map_key(pending, View); Now - Last < 5000 ->
            terminal(Id, failed, State);
        _ -> start(Id, State#{restarts => Restarts#{Id => Now}})
    end.

forget(Id, #{workers := Workers, notified := Notified} = State) ->
    {{_, Ref}, Remaining} = maps:take(Id, Workers),
    demonitor(Ref, [flush]),
    share(Id, #{}, State#{workers := Remaining, notified := maps:remove(Id, Notified)}).

accept(Id, denied, State) ->
    {reply, stop, terminal(Id, ended, forget(Id, State))};
accept(Id, {#{html := Html} = View, Outputs}, #{regions := Regions, limits := Limits} = State) ->
    #{instance := Instance} = maps:get(Id, Regions),
    Size = byte_size(Html) + lists:sum([byte_size(Bin) ||
        {Key, #{html := Bin}} <- maps:to_list(Regions), Key =/= Id]),
    case Size =< maps:get(render_bytes, Limits) of
        true -> {reply, ok, share(Id, Outputs, update(Id, View#{instance => Instance}, State))};
        false -> {reply, stop, terminal(Id, failed, forget(Id, State))}
    end.

terminal(Id, Reason, #{regions := Regions} = State) ->
    View = maps:with([instance, ack], maps:get(Id, Regions)),
    update(Id, View#{Reason => true}, State).

%% Keep the latest value per receiving input outside the browser snapshot.
%% A slow worker needs one wake-up, regardless of how many values changed.
share(Id, Outputs, #{targets := Targets} = State) ->
    lists:foldl(fun({Key, To, Name}, #{inputs := Inputs} = S) ->
        Values = maps:get(To, Inputs, #{}),
        Value = maps:get(Key, Outputs, none),
        case maps:get(Name, Values, none) of
            Value -> S;
            _ -> wake(To, S#{inputs := Inputs#{To => Values#{Name => Value}}})
        end
    end, State, maps:get(Id, Targets, [])).

wake(Id, #{workers := Workers, notified := Notified} = State)
        when is_map_key(Id, Workers), not is_map_key(Id, Notified) ->
    {Pid, _} = maps:get(Id, Workers),
    zev_live_worker:inputs_changed(Pid),
    State#{notified := Notified#{Id => true}};
wake(_, State) -> State.

update(Id, View, #{regions := Regions} = State) when map_get(Id, Regions) =:= View -> State;
update(Id, View, #{topic := Topic, regions := Regions, version := Version} = State) ->
    zev_events:publish(Topic),
    State#{regions := Regions#{Id => View}, version := Version + 1}.
