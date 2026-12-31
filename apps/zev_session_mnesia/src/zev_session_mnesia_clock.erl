%% Persist wall-clock deadlines; use elapsed monotonic time within a worker.
%% Re-anchor after every sample so a forward jump followed by a backward jump
%% cannot freeze expiry until the wall clock catches up.
-module(zev_session_mnesia_clock).
-moduledoc false.
-compile(warn_missing_doc).
-export([start/3, advance/3]).

start(Wall, Mono, HighWater) when Wall >= HighWater -> {ok, {Wall, Mono}};
start(_, _, _) -> {error, clock_behind}.

advance({Previous, Anchor}, Wall, Mono) ->
    Now = max(Wall, Previous + max(0, Mono - Anchor)),
    {Now, {Now, Mono}}.
