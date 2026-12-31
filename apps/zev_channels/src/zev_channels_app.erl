-module(zev_channels_app).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(application).
-export([start/2, stop/1]).
-doc false.
start(_, _) -> zev_channels_sup:start_link().
-doc false.
stop(_) -> ok.
