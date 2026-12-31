-module(zev_distribution_SUITE).
-export([suite/0, all/0, distribution/1]).

%% The full run builds every package, then several independent applications
%% with their own native SQLite builds. Individual commands keep their limits.
suite() -> [{timetrap, {minutes, 60}}].
all() -> [distribution].
distribution(_) ->
    Options = [{Key, ct:get_config(Key, Default)} || {Key, Default} <-
        [{published, false}, {integration, false}, {packages, undefined}]],
    zev_distribution:check(ct:get_config(root), [{K, V} || {K, V} <- Options, V =/= undefined]).
