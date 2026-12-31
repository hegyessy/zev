%% Only the writer migrates, seeds and edits the Commons board. The reader
%% keeps one local view for all its Live sessions, refreshed from the same file.
-module(cluster_board).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/2, start_link/3, version/0, read/0, patch/1, refresh/1, stats/0]).
-export([init/1, handle_call/3, handle_continue/2, handle_cast/2, handle_info/2, terminate/2]).

start_link(Role, File) ->
    start_link(Role, File, #{shared => true, window => mailbox}).

start_link(Role, File, Options) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, {Role, File, Options}, []).

version() -> gen_server:call(?MODULE, version).
read() ->
    zev_metrics:read(fun() -> cached(fun() -> gen_server:call(?MODULE, read) end) end).
%% Only a server-held channel baseline can request this transition.
patch(Base) ->
    zev_metrics:read(fun() ->
        case ets:lookup_element(board_store, patch, 2) of
            {Base, Version, Changed} -> {patch, Version, Changed};
            {_, Base, _} -> {patch, Base, []};
            _ -> catch_up(Base)
        end
    end).

%% Moves never delete cards. A slow reader can reconstruct its changes
%% from the current rows alone, even if a card moved more than once.
catch_up(Base) ->
    case ets:lookup(board_store, stamped) of
        [{_, {V, Rows}}] when Base < V ->
            {patch, V, [Row || {Changed, Row} <- Rows, Changed > Base]};
        _ -> {full, ets:lookup_element(board_store, view, 2)}
    end.

refresh(Hint) -> gen_server:call(?MODULE, {refresh, Hint}).
stats() -> gen_server:call(?MODULE, stats).

init({writer, File, Options}) ->
    {ok, Owner} = board_store:start_link(board_store, File, crypto:strong_rand_bytes(32), Options),
    {ok, Signal, Hub} = zev_events:subscribe([board_store]),
    monitor(process, Hub),
    {Version, _} = cached(fun board_store:read/0),
    {ok, (initial(Version))#{owner => Owner, signal => Signal}};
init({reader, File, #{shared := Shared} = Options}) ->
    {ok, Db} = zev_store:open(File, [board_card]),
    {{Version, _} = View, Cards} = load(Db),
    case Shared of
        true -> ets:new(board_store, [named_table, protected, {read_concurrency, true}]);
        false -> ok
    end,
    State = store(View, Cards, (initial(Version))#{db => Db, options => Options}),
    ok = zev_events:publish(board_store),
    {ok, State}.

store({Version, _} = View, Cards, #{version := From, options := Options} = State) ->
    case Options of
        #{delta := Mode} when Mode =:= single; Mode =:= indexed ->
            board_store:snapshot(board_store, View, {Mode, From, Cards});
        #{shared := true} -> true = ets:insert(board_store, {view, View});
        _ -> ok
    end,
    State#{view => View, version := Version}.

%% Count relay lookups on the writer (store calls or ETS) and SQLite
%% loads on the reader. Session reads are measured separately.
initial(Version) -> #{version => Version, reads => 1, updates => 0, ignored => 0, repairs => 0}.

handle_call(version, _, State) ->
    {reply, maps:get(version, State), State};
handle_call(read, _, #{view := View} = State) ->
    {reply, View, State};
handle_call(read, _, State) ->
    %% A local subscriber can wake before the writer's relay does.
    {reply, board_store:read(), State};
handle_call(stats, _, State) ->
    {reply, maps:with([version, reads, updates, ignored, repairs], State), State};
handle_call({refresh, Hint}, _, #{version := V, ignored := N} = State)
        when is_integer(Hint), Hint =< V ->
    {reply, ok, State#{ignored := N + 1}};
handle_call({refresh, Hint}, _, #{db := Db, version := V, reads := N, updates := U} = State)
        when is_integer(Hint); Hint =:= force ->
    Next = State#{reads := N + 1},
    case load(Db) of
        {{New, _} = View, Cards} when New > V ->
            Updated = store(View, Cards, Next#{updates := U + 1}),
            Result = case Hint of
                force -> Updated#{repairs := maps:get(repairs, State) + 1};
                _ -> Updated
            end,
            {reply, ok, Result, {continue, publish}};
        _ -> {reply, ok, Next}
    end.

handle_continue(publish, State) ->
    ok = zev_events:publish(board_store),
    {noreply, State}.

handle_cast(_, State) -> {noreply, State}.

handle_info(zev_events_changed, #{signal := Signal, version := V, reads := N, updates := U} = State) ->
    ok = zev_events:acknowledge(Signal),
    {New, _} = cached(fun board_store:read/0),
    Next = State#{reads := N + 1},
    case New > V of
        true ->
            cluster_link:dirty(board),
            {noreply, Next#{version := New, updates := U + 1}};
        false -> {noreply, Next}
    end;
handle_info({'DOWN', _, process, _, _}, State) -> {stop, notifier_down, State};
handle_info(_, State) -> {noreply, State}.

%% A table disappears with its owner. During startup (or without caching),
%% let the normal call wait for initialization. Never serve a retired row.
cached(Fallback) ->
    case ets:whereis(board_store) of
        undefined -> Fallback();
        Table ->
            try ets:lookup_element(Table, view, 2)
            catch error:badarg -> Fallback() end
    end.

%% Derive the version and every card from one SELECT. Even a future hint
%% cannot advance this cache past the latest committed change.
load(Db) ->
    {ok, Rows} = zev_store:all(Db, board_card),
    Version = lists:max([V || #{changed := V} <- Rows]),
    Cards = [{Id, Rev, Lane, Title} ||
        #{id := Id, '__meta__' := #{revision := Rev}, lane := Lane, title := Title} <- Rows],
    {{Version, lists:sort(Cards)}, #{Id => C || #{id := Id} = C <- Rows}}.

terminate(_, #{owner := Owner}) -> gen_server:stop(Owner);
terminate(_, #{db := Db}) -> zev_store:close(Db).
