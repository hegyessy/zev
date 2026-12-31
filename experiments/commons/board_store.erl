%% One owner per SQLite file. Only this process writes to the board.
-module(board_store).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/3, start_link/4, read/0, read/1, unlock/1, edit/3, snapshot/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

start_link(Name, File, Key) ->
    start_link(Name, File, Key, #{}).

start_link(Name, File, Key, Options) ->
    gen_server:start_link({local, Name}, ?MODULE, {Name, File, Key, Options}, []).

read() -> read(?MODULE).
read(Name) -> gen_server:call(Name, read).
unlock(Key) -> gen_server:call(?MODULE, {unlock, Key}).
edit(Name, Role, Action) -> gen_server:call(Name, {edit, Role, Action}).

init({Name, File, Key, Options}) ->
    case Options of
        #{shared := true} -> ets:new(Name, [named_table, protected, {read_concurrency, true}]);
        _ -> ok
    end,
    {ok, load(#{name => Name, file => File, key => Key, options => Options})}.

load(#{name := Name, file := File, options := Options} = State) ->
    {ok, Db} = zev_store:open(File, [board_card]),
    ok = zev_store:migrate(Db),
    {ok, Rows} = zev_store:all(Db, board_card),
    Cards = case Rows of
        [] -> seed(Db);
        _ -> Rows
    end,
    Version = lists:max([V || #{changed := V} <- Cards]),
    Ready = State#{db => Db, version => Version, announced => Version,
        batch => zev_batch:new(maps:get(window, Options, 0)),
        cards => #{Id => C || #{id := Id} = C <- Cards}},
    snapshot(Ready),
    ok = zev_events:publish(Name),
    Ready.

%% Cache only committed, audience-independent rows. A join can read immediately
%% after a successful edit even when its notification is still queued.
snapshot(#{name := Name, options := #{delta := Mode}, announced := From, cards := Cards} = State)
        when Mode =:= single; Mode =:= indexed ->
    snapshot(Name, view(State), {Mode, From, Cards});
snapshot(#{name := Name, options := #{shared := true}} = State) ->
    true = ets:insert(Name, {view, view(State)});
snapshot(_) -> ok.

%% Install the snapshot and latest move set together. Older baselines
%% use either the full view or the optional last-change number on each card.
snapshot(Name, {Version, Rows} = View, {Mode, From, Cards}) ->
    Changed = [Row || {Id, _, _, _} = Row <- Rows, maps:get(changed, maps:get(Id, Cards)) > From],
    Extra = case Mode of
        single -> [];
        indexed ->
            %% Keep one last-change number per current card, never past boards.
            Stamped = [{maps:get(changed, maps:get(Id, Cards)), Row} || {Id, _, _, _} = Row <- Rows],
            [{stamped, {Version, Stamped}}]
    end,
    true = ets:insert(Name, [{view, View}, {patch, {From, Version, Changed}} | Extra]).

notify({wait, Batch}, State) -> State#{batch := Batch};
notify({flush, Batch}, #{name := Name, version := Version} = State) ->
    ok = zev_events:publish(Name),
    State#{batch := Batch, announced := Version}.

seed(Db) ->
    Tasks = [{~"todo", ~"Mark the northern trail"},
             {~"todo", ~"Pack spare radio batteries"},
             {~"todo", ~"Check tide tables"},
             {~"doing", ~"Map the estuary"},
             {~"doing", ~"Survey nesting sites"},
             {~"done", ~"Confirm field permits"}],
    {ok, Rows} = zev_store:transaction(Db, fun(Tx) ->
        {ok, [begin
                  {ok, Row} = zev_store:create(Tx, board_card,
                      #{title => Title, lane => Lane, changed => Seq}),
                  Row
              end || {Seq, {Lane, Title}} <- lists:enumerate(Tasks)]}
    end),
    Rows.

view(#{version := Version, cards := Cards}) ->
    List = [{Id, Rev, Lane, Title} ||
        Id := #{'__meta__' := #{revision := Rev}, lane := Lane, title := Title} <- Cards],
    {Version, lists:sort(List)}.

handle_call(read, _, State) ->
    {reply, view(State), State};
handle_call({unlock, Supplied}, _, #{key := Key} = State) ->
    Valid = byte_size(Key) =:= byte_size(Supplied) andalso crypto:hash_equals(Key, Supplied),
    {reply, Valid, State};
handle_call({edit, editor, Action}, _, #{cards := Cards, version := V, batch := Batch} = State) ->
    case write(Action, State, V + 1) of
        {ok, #{id := Id} = Card} ->
            %% Publish only committed records. A subscriber can skip intermediate views.
            Next = State#{cards := Cards#{Id => Card}, version := V + 1},
            snapshot(Next),
            {reply, {ok, Id}, notify(zev_batch:mark(Batch), Next)};
        stale -> {reply, {error, conflict}, State};
        {error, _} = Error ->
            %% A failed store call may leave a retired handle or a stale cache.
            %% Reopen the durable board without replaying the user's command.
            _ = zev_store:close(maps:get(db, State)),
            {reply, Error, load(State)};
        Error -> {reply, Error, State}
    end;
handle_call({edit, _, _}, _, State) -> {reply, forbidden, State}.

handle_cast(_, State) -> {noreply, State}.
handle_info(Msg, #{batch := Batch} = State) ->
    {noreply, notify(zev_batch:handle_info(Msg, Batch), State)}.

terminate(_, #{db := Db}) -> zev_store:close(Db).

%% Bound the worst-case HTML of a complete editor view, including escaping.
write({create, _}, #{cards := Cards}, _) when map_size(Cards) >= 160 -> full;
write({create, Input}, #{db := Db}, V) when is_binary(Input), byte_size(Input) =< 320 ->
    Title = string:trim(Input),
    case Title =/= ~"" andalso string:length(Title) =< 80 andalso
            re:run(Title, ~B/\p{Cc}/, [unicode, {capture, none}]) =:= nomatch of
        true -> zev_store:create(Db, board_card, #{title => Title, lane => ~"todo", changed => V});
        false -> invalid
    end;
write({move, Id, Rev, To}, #{db := Db, cards := Cards}, V)
        when To =:= ~"todo"; To =:= ~"doing"; To =:= ~"done" ->
    %% Compare the revision seen by this writer, never a global board version.
    case Cards of
        #{Id := #{'__meta__' := #{revision := Rev}, lane := From} = Card} when From =/= To ->
            zev_store:update(Db, Card, #{lane => To, changed => V});
        #{Id := #{'__meta__' := #{revision := Rev}}} -> invalid;
        _ -> stale
    end;
write(_, _, _) -> invalid.
