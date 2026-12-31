%% Test-only controls never cross the HTTP boundary.
-module(private_live_store).
-behaviour(gen_server).
-behaviour(zev_session_store).
-export([start_link/0, allowed/2, read/1, subscribe/1, change/3, command/1, request/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).
start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
allowed(Actor, Record) -> gen_server:call(?MODULE, {allowed, Actor, Record}).
read(Record) -> gen_server:call(?MODULE, {read, Record}).
subscribe(Record) -> gen_server:call(?MODULE, {subscribe, Record}).
change(Actor, Record, Op) -> gen_server:call(?MODULE, {change, Actor, Record, Op}).
command(Op) -> gen_server:call(?MODULE, {command, Op}).
request(Ref, Op) ->
    case gen_server:call(?MODULE, available) of
        true -> zev_session_memory:request(Ref, Op);
        false -> {error, unavailable}
    end.
init([]) -> {ok, initial()}.
initial() -> #{roles => [~"alice", ~"bob"], grants => [{~"alice", ~"alice"}, {~"bob", ~"bob"}],
    rows => #{~"alice" => [], ~"bob" => []}, subscribers => #{}, mounts => 0, writes => 0, available => true}.
allowed(Actor, Record, #{roles := Roles, grants := Grants}) ->
    lists:member(Actor, Roles) andalso lists:member({Actor, Record}, Grants).
handle_call({allowed, Actor, Record}, _, S) -> {reply, allowed(Actor, Record, S), S};
handle_call({read, Record}, _, #{rows := Rows} = S) -> {reply, maps:get(Record, Rows), S};
handle_call({subscribe, Record}, {Pid, _}, #{subscribers := Subs, mounts := Mounts} = S) ->
    case maps:is_key(Pid, Subs) of false -> monitor(process, Pid); true -> ok end,
    {reply, ok, S#{subscribers := Subs#{Pid => Record}, mounts := Mounts + 1}};
handle_call({change, Actor, Record, Op}, _, S) ->
    case allowed(Actor, Record, S) of
        false -> {reply, denied, S};
        true -> {reply, ok, write(Record, Op, S)}
    end;
handle_call(available, _, S) -> {reply, maps:get(available, S), S};
handle_call({command, ~"reset"}, _, #{subscribers := Subs}) ->
    {reply, true, (initial())#{subscribers := Subs}};
handle_call({command, ~"revoke-grant"}, _, S) ->
    %% Deliberately no notification: prove the idle authorization recheck.
    {reply, true, S#{grants := [{~"bob", ~"bob"}]}};
handle_call({command, ~"revoke-role"}, _, S) -> {reply, true, S#{roles := [~"bob"]}};
handle_call({command, ~"outage"}, _, S) -> {reply, true, S#{available := false}};
handle_call({command, ~"recover"}, _, S) -> {reply, true, S#{available := true}};
handle_call({command, ~"publish-alice"}, _, S) -> {reply, true, write(~"alice", {add, ~"Alice secret"}, S)};
handle_call({command, ~"crash"}, _, #{subscribers := Subs} = S) ->
    [exit(Pid, kill) || Pid <- maps:keys(Subs)], {reply, true, S};
handle_call({command, ~"stats"}, _, #{subscribers := Subs, writes := Writes} = S) ->
    {reply, #{subscribers => map_size(Subs), mounts => maps:get(mounts, S), writes => Writes}, S}.
write(Record, Op, #{rows := Rows, subscribers := Subs, writes := Writes} = S) ->
    Todos = maps:get(Record, Rows),
    Next = case Op of
        {add, Title} -> Todos ++ [#{id => integer_to_binary(Writes + 1), title => Title, done => false}];
        {complete, Id} -> [case maps:get(id, Todo) of Id -> Todo#{done := true}; _ -> Todo end || Todo <- Todos]
    end,
    maps:foreach(fun(Pid, Topic) -> case Topic of Record -> Pid ! refresh; _ -> ok end end, Subs),
    S#{rows := Rows#{Record => Next}, writes := Writes + 1}.
handle_cast(_, S) -> {noreply, S}.
handle_info({'DOWN', _, process, Pid, _}, #{subscribers := Subs} = S) ->
    {noreply, S#{subscribers := maps:remove(Pid, Subs)}};
handle_info(_, S) -> {noreply, S}.
