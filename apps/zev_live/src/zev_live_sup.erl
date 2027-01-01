-module(zev_live_sup).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(supervisor).
-export([start_link/0, init/1]).
start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, root).
init(root) ->
    {ok, {#{strategy => rest_for_one, intensity => 3, period => 5}, [
        #{id => zev_live_registry, start => {zev_live_registry, start_link, []}},
        #{id => zev_live_workers, type => supervisor,
          start => {supervisor, start_link, [{local, zev_live_workers}, ?MODULE, workers]}}
    ]}};
init(workers) -> {ok, {#{strategy => one_for_one}, []}}.
