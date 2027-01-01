-module(zev_channels_sup).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(supervisor).
-export([start_link/0, init/1]).
-doc false.
start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, []).
-doc false.
init([]) ->
    %% Membership and notification flags describe the same subscriptions. Reset
    %% both after either worker crashes, and let the supervisor await pg's exit
    %% before starting it again.
    {ok, {#{strategy => one_for_all, intensity => 3, period => 5},
        [#{id => zev_events_pg, start => {pg, start_link, [zev_events_pg]}},
         #{id => zev_events, start => {zev_events, start_link, []}}]}}.
