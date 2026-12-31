-module(zev_runtime).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(application).
-export([start/2, stop/1]).

start(_Type, _Args) -> zev_sup:start_link().
stop(_State) -> ok.
