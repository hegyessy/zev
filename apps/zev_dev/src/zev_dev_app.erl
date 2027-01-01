-module(zev_dev_app).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(application).
-behaviour(supervisor).
-export([start/2, stop/1, init/1]).
start(_, _) -> supervisor:start_link({local, zev_dev_sup}, ?MODULE, []).
stop(_) -> ok.
%% A watcher serves one developer, and losing live reload for the rest of the
%% session costs more than a few restarts. OTP's default, one restart in five
%% seconds, gives up at the second failure of a burst, and a save and the build
%% it starts are that close together. Ten restarts a minute rides out a burst. A
%% watcher that fails on every 500 ms poll still uses them up in about five
%% seconds and stops with a supervisor report instead of looping forever.
init([]) -> {ok, {#{strategy => one_for_one, intensity => 10, period => 60}, []}}.
