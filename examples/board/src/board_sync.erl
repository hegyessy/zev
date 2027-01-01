%% Poll as well as accepting post-commit hints. If a writer dies between
%% COMMIT and notifying us, connected readers still converge.
-module(board_sync).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/0, changed/1, init/1, handle_call/3, handle_info/2, handle_cast/2]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
changed(Version) -> gen_server:cast(?MODULE, {changed, Version}).

init([]) -> self() ! check, {ok, -1}.
handle_info(check, Last) ->
    Next = case board_site:run(fun board_store:read/1) of
        {ok, #{revision := V}} -> notify(V, Last);
        _ -> Last
    end,
    erlang:send_after(2000, self(), check),
    {noreply, Next};
handle_info(_, Last) -> {noreply, Last}.

handle_cast({changed, V}, Last) -> {noreply, notify(V, Last)};
handle_cast(_, Last) -> {noreply, Last}.
handle_call(_, _, Last) -> {reply, unsupported, Last}.

notify(V, Last) when V > Last ->
    ok = zev_events:publish(board),
    V;
notify(_, Last) -> Last.
