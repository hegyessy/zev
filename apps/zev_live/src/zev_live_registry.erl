%% A bounded directory on each node. Connected BEAM nodes are trusted peers;
%% public identifiers contain no PID, node name, session or record identifier.
-module(zev_live_registry).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([start_link/0, attach/5, lookup/2, available/3, available/4]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
%% Advisory preflight before opening an HTTP stream; attach remains authoritative.
available(Document, Binding, Session) ->
    available(Document, Binding, Session, #{}).
available(Document, Binding, Session, Context) ->
    try gen_server:call(?MODULE, {available, Document, Binding, Session, anonymous(Context)}, 1500)
    catch exit:_ -> {error, unavailable} end.
attach(Id, Document, Binding, Owner, #{session := Session} = Args) when is_binary(Session) ->
    %% Retire a previous connection even when a reconnect reaches another node.
    %% This is best effort: partitions and simultaneous reconnects can remount.
    %% Never run peer calls inside the registry loop (peers may reconnect too).
    peers({retire, Document, Binding}),
    gen_server:call(?MODULE, {attach, Id, Document, Binding, Owner, Args}, 1500).
lookup(Id, Binding) ->
    case gen_server:call(?MODULE, {lookup, Id, Binding}, 1500) of
        {ok, _} = Found -> Found;
        {error, gone} ->
            {Replies, _Unavailable} = peers({lookup, Id, Binding}),
            case [Pid || {_, {ok, Pid}} <- Replies, is_pid(Pid)] of
                [Pid | _] -> {ok, Pid};
                [] -> {error, gone}
            end
    end.
peers(Request) -> gen_server:multi_call(nodes(), ?MODULE, Request, 1000).

%% Only middleware state counts. Route parameters and headers are untrusted.
anonymous(#{state := #{user_id := Id}}) when is_integer(Id); is_binary(Id), Id =/= <<>> -> 0;
anonymous(_) -> 1.

init([]) ->
    process_flag(sensitive, true),
    {ok, #{connections => #{}, tabs => #{}, counts => #{}, anonymous => 0, limits => zev_live_config:limits()}}.

handle_call({available, Document, Binding, Session, Anonymous}, _, State) ->
    %% Discount the tab being replaced without retiring it during preflight.
    {Reply, _} = capacity(Session, Anonymous, without_tab({Document, Binding}, State)),
    {reply, Reply, State};
handle_call({attach, Id, Document, Binding, Owner, #{session := Session} = Args}, _, State) ->
    Key = {Document, Binding},
    Anonymous = anonymous(maps:get(context, Args, #{})),
    case capacity(Session, Anonymous, retire(Key, State)) of
        {ok, Next} -> start_document(Id, Key, Owner, Args, Anonymous, Next);
        {Error, Next} -> {reply, Error, Next}
    end;
handle_call({retire, Document, Binding}, _, State) ->
    {reply, ok, retire({Document, Binding}, State)};
handle_call({lookup, Id, Binding}, _, #{connections := Connections} = State) ->
    %% Binding is checked by the owning registry, including for peer requests.
    Reply = case maps:find(Id, Connections) of
        {ok, #{key := {_, Binding}, pid := Pid}} ->
            case is_process_alive(Pid) of true -> {ok, Pid}; false -> {error, gone} end;
        _ -> {error, gone}
    end,
    {reply, Reply, State};
handle_call(_, _, State) -> {reply, {error, unavailable}, State}.

handle_cast(_, State) -> {noreply, State}.
handle_info({{down, Id}, Ref, process, Pid, _}, #{connections := Connections} = State) ->
    %% A late signal must never release a successor's slot.
    case Connections of
        #{Id := #{ref := Ref, pid := Pid}} -> {noreply, remove(Id, State)};
        _ -> {noreply, State}
    end;
handle_info(_, State) -> {noreply, State}.
format_status(Status) -> Status#{state => redacted, message => redacted, reason => redacted}.

without_tab(Key, #{tabs := Tabs} = State) ->
    case Tabs of
        #{Key := Id} -> remove(Id, State);
        _ -> State
    end.

retire(Key, #{tabs := Tabs, connections := Connections} = State) ->
    case Tabs of
        #{Key := Id} ->
            #{pid := Pid, ref := Ref} = maps:get(Id, Connections),
            demonitor(Ref),
            exit(Pid, shutdown),
            remove(Id, State);
        _ -> State
    end.

remove(Id, #{connections := Connections, tabs := Tabs, counts := Counts} = State) ->
    {#{key := Key, session := Session, anonymous := Anonymous}, Remaining} = maps:take(Id, Connections),
    Next = case maps:get(Session, Counts) of
        1 -> maps:remove(Session, Counts);
        N -> Counts#{Session := N - 1}
    end,
    State#{anonymous := maps:get(anonymous, State) - Anonymous, connections := Remaining, tabs := maps:remove(Key, Tabs), counts := Next}.

capacity(Session, Anonymous, #{connections := Connections} = State) ->
    case check(Session, Anonymous, State) of
        ok -> {ok, State};
        _ ->
            %% A caller can observe a death before the monitor signal reaches
            %% us. Only check unrelated processes if we would refuse admission.
            Live = maps:fold(fun(Id, #{pid := Pid}, Acc) ->
                case is_process_alive(Pid) of
                    true -> Acc;
                    false -> remove(Id, Acc)
                end
            end, State, Connections),
            {check(Session, Anonymous, Live), Live}
    end.

check(Session, Incoming, #{connections := Connections, counts := Counts, anonymous := Anonymous,
        limits := #{max_connections := Max, max_connections_per_session := PerSession,
                    max_anonymous_connections := AnonymousMax}}) ->
    Count = maps:get(Session, Counts, 0),
    if
        Count >= PerSession -> {error, {capacity, session}};
        map_size(Connections) >= Max -> {error, {capacity, node}};
        Anonymous + Incoming > AnonymousMax -> {error, {capacity, anonymous}};
        true -> ok
    end.

start_document(Id, Key, Owner, #{session := Session} = Args, Anonymous,
        #{connections := Connections, tabs := Tabs, counts := Counts} = State) ->
    %% A random identifier collision must not overwrite another connection.
    case maps:is_key(Id, Connections) of
        true -> {reply, {error, unavailable}, State};
        false ->
            Spec = #{id => Id, start => {zev_live_document, start_link, [Owner, Args]},
                restart => temporary, shutdown => 1000},
            case supervisor:start_child(zev_live_workers, Spec) of
                {ok, Pid} ->
                    Ref = monitor(process, Pid, [{tag, {down, Id}}]),
                    Entry = #{pid => Pid, ref => Ref, key => Key, session => Session, anonymous => Anonymous},
                    Count = maps:get(Session, Counts, 0),
                    {reply, {ok, Pid}, State#{anonymous := maps:get(anonymous, State) + Anonymous,
                        connections := Connections#{Id => Entry},
                        tabs := Tabs#{Key => Id}, counts := Counts#{Session => Count + 1}}};
                _ -> {reply, {error, unavailable}, State}
            end
    end.
