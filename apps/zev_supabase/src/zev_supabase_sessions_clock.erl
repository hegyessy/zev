%% Persist Unix deadlines; never persist a VM's monotonic clock.
-module(zev_supabase_sessions_clock).
-moduledoc false.
-compile(warn_missing_doc).
-export([start/3, advance/3, sample/0]).

start(Wall, Mono, HighWater) when Wall >= HighWater -> {ok, {Wall, Mono}};
start(_, _, _) -> {error, clock_behind}.

advance({Previous, Anchor}, Wall, Mono) ->
    Now = max(Wall, Previous + max(0, Mono - Anchor)),
    {Now, {Now, Mono}}.

sample() ->
    Mono = erlang:monotonic_time(millisecond),
    {Mono + erlang:time_offset(millisecond), Mono}.
