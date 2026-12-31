-module(zev_dev_app).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(application).
-behaviour(supervisor).
-export([start/2, stop/1, init/1]).
start(_, _) -> supervisor:start_link({local, zev_dev_sup}, ?MODULE, []).
stop(_) -> ok.
init([]) -> {ok, {#{strategy => one_for_one}, []}}.
