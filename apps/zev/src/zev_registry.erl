%% Local via names outlive the framework application when a site is embedded
%% in another supervision tree. Only names and pids are retained, never sessions.
%% Reads are direct; a supervised process serializes the infrequent mutations.
-module(zev_registry).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([start_link/0, register_name/2, unregister_name/1, whereis_name/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
register_name(Name, Pid) -> gen_server:call(?MODULE, {register, Name, Pid}).
unregister_name(Name) ->
    %% During framework shutdown embedded processes can still terminate. Dead
    %% entries are ignored by readers and removed when the registry restarts.
    try gen_server:call(?MODULE, {unregister, Name, self()})
    catch exit:{noproc, _} -> ok; exit:{normal, _} -> ok; exit:{shutdown, _} -> ok
    end.
whereis_name(Name) ->
    case maps:get(Name, persistent_term:get(?MODULE, #{}), undefined) of
        undefined -> undefined;
        Pid -> case is_process_alive(Pid) of true -> Pid; false -> undefined end
    end.

init([]) ->
    Live = maps:filter(fun(_, Pid) -> is_process_alive(Pid) end,
        persistent_term:get(?MODULE, #{})),
    State = maps:map(fun(_, Pid) -> {Pid, monitor(process, Pid)} end, Live),
    {ok, publish(State)}.

handle_call({register, Name, Pid}, _, State) ->
    case whereis_name(Name) of
        undefined ->
            Next = remove(Name, State),
            {reply, yes, publish(Next#{Name => {Pid, monitor(process, Pid)}})};
        _ -> {reply, no, State}
    end;
handle_call({unregister, Name, Pid}, _, State) ->
    %% An old process cannot unregister its replacement.
    Next = case maps:find(Name, State) of
        {ok, {Pid, _}} -> remove(Name, State);
        _ -> State
    end,
    {reply, ok, publish(Next)}.
handle_cast(_, State) -> {noreply, State}.
handle_info({'DOWN', Ref, process, Pid, _}, State) ->
    {noreply, publish(maps:filter(fun(_, Entry) -> Entry =/= {Pid, Ref} end, State))};
handle_info(_, State) -> {noreply, State}.

remove(Name, State) ->
    case maps:take(Name, State) of
        {{_, Ref}, Next} -> demonitor(Ref, [flush]), Next;
        error -> State
    end.
publish(State) ->
    persistent_term:put(?MODULE, maps:map(fun(_, {Pid, _}) -> Pid end, State)),
    State.
