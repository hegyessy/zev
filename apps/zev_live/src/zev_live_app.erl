-module(zev_live_app).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(application).
-export([start/2, stop/1]).
start(_, _) -> zev_live_sup:start_link().
stop(_) -> ok.
