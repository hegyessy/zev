%% One supervised writer per document or poll. Keep the voter list private.
-module(station_room).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/1, read/1, snapshot/1, cursor/3, edit/4, vote/2, subscribe/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link(Name) -> gen_server:start_link({local, Name}, ?MODULE, Name, []).
snapshot(Name) -> gen_server:call(Name, snapshot).
read(Name) -> gen_server:call(Name, read).
cursor(Name, Guest, Position) -> gen_server:call(Name, {cursor, Guest, Position}).
edit(Name, Epoch, Version, Edit) ->
    gen_server:call(Name, {edit, Epoch, Version, Edit}).
vote(Voter, Choice) -> gen_server:call(station_poll, {vote, Voter, Choice}).

subscribe(Name, #{live := #{connected := Connected}}) ->
    case Connected of
        false -> undefined;
        true ->
            {ok, Signal, _} = zev_events:subscribe([Name]),
            Signal
    end.

init(Name) ->
    %% Readers of a restarted room must see the reset.
    ok = zev_events:publish(Name),
    {ok, initial(Name)}.

initial(station_poll) ->
    #{name => station_poll, votes => #{}, batch => zev_batch:new(0),
        view => #{~"ridge" => 0, ~"lake" => 0}};
initial(Name) ->
    Text = ~"""
        # Dawn survey

        Meet by the ranger station at 06:30.

        ## Field kit
        - Binoculars
        - Pocket notebook
        - Water
        """,
    Note = #{epoch => binary:encode_hex(crypto:strong_rand_bytes(16)), version => 0,
        ids => [], text => ~""},
    {ok, First} = station_editor:apply_edit(Note, [Text]),
    #{name => Name, cursors => zev_presence:new(), note => First,
        batch => zev_batch:new(16, leading), view => station_editor:preview(First)}.

handle_call(snapshot, _, #{note := Note} = State) -> {reply, Note, State};
handle_call(read, _, #{view := Html, cursors := Cursors} = State) ->
    {reply, {Html, zev_presence:values(Cursors)}, State};
handle_call({cursor, Guest, Position}, {Pid, _}, #{cursors := Cursors} = State) ->
    %% One cursor per connected component. The browser never chooses a guest ID.
    Cursor = [Guest | Position],
    case zev_presence:find(Pid, Cursors) of
        {ok, Cursor} -> {reply, ok, State};
        _ ->
            Next = zev_presence:put(Pid, Cursor, Cursors),
            {reply, ok, notify(State#{cursors := Next})}
    end;
handle_call(read, _, #{view := View} = State) -> {reply, View, State};
handle_call({edit, Epoch, Version, Edit}, _,
        #{note := #{epoch := Epoch, version := Current} = Note, view := View} = State)
        when Version =:= Current; Version > 0, Version < Current, is_tuple(Edit) ->
    case station_editor:apply_edit(Note, Edit) of
        {ok, Next} -> change(station_editor:advance(Edit, Note, Next, View), State#{note := Next}, {ok, Next});
        %% A concurrent write may have exhausted the space available.
        %% Let the browser merge and offer to shorten its pending draft.
        invalid when Version =:= Current -> {reply, invalid, State};
        _ -> {reply, {conflict, Note}, State}
    end;
handle_call({edit, _, _, _}, _, #{note := Note} = State) ->
    {reply, {conflict, Note}, State};
handle_call({vote, Voter, Choice}, _, #{votes := Votes, view := View} = State)
        when is_map_key(Choice, View) ->
    case maps:find(Voter, Votes) of
        {ok, Choice} -> {reply, ok, State};
        error when map_size(Votes) >= 4096 -> {reply, full, State};
        Previous ->
            Counts = case Previous of
                error -> View;
                {ok, Old} -> View#{Old := maps:get(Old, View) - 1}
            end,
            change(Counts#{Choice := maps:get(Choice, Counts) + 1},
                State#{votes := Votes#{Voter => Choice}}, ok)
    end.

change(View, State, Reply) ->
    {reply, Reply, notify(State#{view := View})}.

%% Commit and acknowledge every edit immediately. Wake readers on the first
%% change, then at most once per display frame during a typing burst.
notify(#{batch := Batch} = State) ->
    announce(zev_batch:mark(Batch), State).

announce({wait, Batch}, State) -> State#{batch := Batch};
announce({flush, Batch}, #{name := Name} = State) ->
    ok = zev_events:publish(Name),
    State#{batch := Batch}.

handle_cast(_, State) -> {noreply, State}.

handle_info({'DOWN', _, process, _, _} = Msg, #{cursors := Cursors} = State) ->
    case zev_presence:down(Msg, Cursors) of
        {_, _, Rest} -> {noreply, notify(State#{cursors := Rest})};
        ignore -> {noreply, State}
    end;
handle_info(Message, #{batch := Batch} = State) ->
    {noreply, announce(zev_batch:handle_info(Message, Batch), State)}.
