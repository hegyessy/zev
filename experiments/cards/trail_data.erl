%% The terminal controls read access and deletion for this local board.
-module(trail_data).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/0, call/1, init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
call(Op) -> gen_server:call(?MODULE, Op).

init([]) -> {ok, #{allowed => true, deleted => false, note => ~"", saves => 0}}.

handle_call({access, Flag}, _, S) -> update(S#{allowed := Flag});
handle_call(delete, _, S) -> update(S#{deleted := true});
handle_call(stats, _, S) -> {reply, maps:with([saves], S), S};
handle_call(_, _, #{allowed := false} = S) -> {reply, denied, S};
handle_call({save, Note}, _, #{saves := N} = S) -> update(S#{note := Note, saves := N + 1});
handle_call(note, _, S) -> {reply, maps:with([saves, note], S), S};
handle_call({read, Path}, _, #{deleted := Deleted} = S) ->
    Cards = [C || {Id, _, _, _} = C <- cards(), not Deleted orelse Id =/= ~"1"],
    {reply, select(Path, Cards), S}.

update(S) ->
    ok = zev_events:publish(trails),
    {reply, ok, S}.

select(~"/board", Cards) -> {list, ~"All", Cards};
select(~"/board?filter=open", Cards) -> {list, ~"Open", [C || {_, open, _, _} = C <- Cards]};
select(~"/board?filter=done", Cards) -> {list, ~"Done", [C || {_, done, _, _} = C <- Cards]};
select(<<"/board?card=", N>>, Cards) when N >= $1, N =< $8 ->
    case lists:keyfind(<<N>>, 1, Cards) of
        false -> missing;
        Card -> {detail, Card}
    end;
select(_, _) -> invalid.

cards() ->
    [{~"1", open, ~"Survey the north trail", ~"Mark the route from the ranger station to the first overlook."},
     {~"2", done, ~"Clear the switchbacks", ~"Move fallen branches off the lower switchbacks."},
     {~"3", open, ~"Check the creek crossing", ~"Measure the gap between the stepping stones after rain."},
     {~"4", done, ~"Replace the trail marker", ~"Install the cedar marker at the fork near mile three."},
     {~"5", open, ~"Map the meadow loop", ~"Record each junction from the east gate to the ridge."},
     {~"6", done, ~"Refill the supply box", ~"Restock gloves and flagging tape at the trailhead."},
     {~"7", open, ~"Inspect the timber bridge", ~"Photograph loose boards and note their position."},
     {~"8", open, ~"Count the summit signs", ~"Check the last mile against the sign inventory."}].

handle_info(_, S) -> {noreply, S}.
handle_cast(_, S) -> {noreply, S}.
