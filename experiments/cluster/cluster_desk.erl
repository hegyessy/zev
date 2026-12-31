%% One in-memory support desk. A projection belongs to a workspace and
%% audience, never a socket. Only the controller can change a grant.
-module(cluster_desk).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/1, command/1, grant/1, current/1, read/1, edit/4]).
-export([init/1, handle_call/3, handle_info/2, handle_cast/2]).

start_link(Strategy) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Strategy, []).

command(Request) -> gen_server:call(?MODULE, Request).

grant(Id) ->
    case ets:lookup(?MODULE, Id) of
        [Grant] -> {ok, Grant};
        [] -> {error, forbidden}
    end.

%% Regranting the same role never revives a revoked membership.
current({Id, _, _} = Grant) -> grant(Id) =:= {ok, Grant}.

read({_, Scope, _} = Grant) ->
    zev_metrics:read(fun() ->
        case current(Grant) of
            false -> #{};
            true ->
                case ets:lookup(?MODULE, Scope) of
                    [{_, View}] -> View;
                    [] -> command({read, Scope})
                end
        end
    end).

edit(Grant, Ticket, Field, Text) -> command({edit, Grant, Ticket, Field, Text}).

init(Strategy) ->
    {Mode, N} = case binary:split(Strategy, ~"-") of
        [M] -> {M, 2};
        [M, ~"16"] -> {M, 16}
    end,
    true = lists:member(Mode, [~"base", ~"cache", ~"group", ~"both"]),
    ets:new(?MODULE, [named_table, protected, {read_concurrency, true}]),
    true = ets:insert(?MODULE, [{Id, scope(Id, N), make_ref()} || Id <- lists:seq(1, 1024)]),
    Sites = [east, west],
    Rows = #{I => #{ticket => I, reply => ~"", note => ~""} || I <- lists:seq(1, 16)},
    Scopes = [{Site, Role} || Site <- Sites, Role <- [agent | lists:seq(1, N)]],
    Window = case Mode of ~"base" -> 0; ~"cache" -> 0; _ -> mailbox end,
    S = #{customers => N, batch => zev_batch:new(Window), rows => maps:from_keys(Sites, Rows),
        shared => Mode =:= ~"cache" orelse Mode =:= ~"both",
        versions => maps:from_keys(Scopes, 0), pending => #{}, builds => 0, edits => 0},
    {ok, cache(Scopes, S)}.

%% The first six are the writers. Then repeat sets of one agent and two
%% customers at each site, cycling through all customer accounts.
scope(Id, _) when Id =< 3 -> {east, agent};
scope(Id, _) when Id =< 6 -> {west, agent};
scope(Id, N) ->
    Site = case (Id - 7) rem 6 < 3 of true -> east; false -> west end,
    case (Id - 7) rem 3 of
        0 -> {Site, agent};
        Offset -> {Site, owner(2 * ((Id - 7) div 6) + Offset, N)}
    end.

owner(I, N) -> (I - 1) rem N + 1.

handle_call(#{~"desk" := ~"stats"}, _, S) ->
    {reply, maps:with([customers, edits, builds], S), S};
handle_call(#{~"desk" := Action, ~"user" := Id}, _, S = #{customers := N})
        when is_integer(Id), Id >= 1, Id =< 1024 ->
    {Site, _} = Original = scope(Id, N),
    case Action of
        ~"downgrade" -> ets:insert(?MODULE, {Id, {Site, 1}, make_ref()});
        ~"restore" -> ets:insert(?MODULE, {Id, Original, make_ref()});
        ~"revoke" -> ets:delete(?MODULE, Id)
    end,
    ok = zev_events:publish({grant, Id}),
    {reply, ok, S};
handle_call({read, Scope}, _, S = #{builds := B}) ->
    {reply, project(Scope, S), S#{builds := B + 1}};
handle_call({edit, {_, {Site, agent}, _} = Grant, I, Field, Text}, _, S)
        when is_integer(I), I >= 1, I =< 16, is_binary(Text), byte_size(Text) =< 160,
             (Field =:= reply orelse Field =:= note) ->
    case current(Grant) of
        true -> {reply, ok, update(Site, I, Field, Text, S)};
        false -> {reply, forbidden, S}
    end;
handle_call(_, _, S) -> {reply, invalid, S}.

update(Site, I, Field, Text, S = #{rows := Rows, versions := Vs, customers := N, edits := E}) ->
    SiteRows = maps:get(Site, Rows),
    Row = maps:get(I, SiteRows),
    %% A note affects only the agents, including its version and wakeups.
    Affected = [{Site, agent} | [{Site, owner(I, N)} || Field =:= reply]],
    Next = lists:foldl(fun(K, Acc) -> Acc#{K := maps:get(K, Acc) + 1} end, Vs, Affected),
    Changed = S#{rows := Rows#{Site := SiteRows#{I := Row#{Field := Text}}},
        versions := Next, edits := E + 1},
    #{pending := Pending, batch := Batch} = Ready = cache(Affected, Changed),
    Keys = maps:merge(Pending, maps:from_keys(Affected, true)),
    notify(zev_batch:mark(Batch), Ready#{pending := Keys}).

project({Site, Role} = Scope, #{rows := Rows, versions := Vs, customers := N}) ->
    Tickets = [case Role of
        agent -> Row;
        _ -> maps:with([ticket, reply], Row)
    end || I := Row <- maps:iterator(maps:get(Site, Rows), ordered),
        Role =:= agent orelse owner(I, N) =:= Role],
    #{workspace => Site, tickets => Tickets, version => maps:get(Scope, Vs)}.

cache(Scopes, #{shared := true, builds := B} = S) ->
    true = ets:insert(?MODULE, [{Scope, project(Scope, S)} || Scope <- Scopes]),
    S#{builds := B + length(Scopes)};
cache(_, S) -> S.

notify({wait, Batch}, S) -> S#{batch := Batch};
notify({flush, Batch}, #{pending := Pending} = S) ->
    lists:foreach(fun(K) -> ok = zev_events:publish({desk, K}) end, maps:keys(Pending)),
    S#{batch := Batch, pending := #{}}.

handle_info(Msg, #{batch := Batch} = S) ->
    {noreply, notify(zev_batch:handle_info(Msg, Batch), S)}.
handle_cast(_, S) -> {noreply, S}.
