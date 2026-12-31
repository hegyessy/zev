-module(zev_sup).
-moduledoc false.
-compile(warn_missing_doc).
-behaviour(supervisor).
-export([start_link/0, init/1]).

start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, []).
init([]) ->
    Registry = #{id => zev_registry, start => {zev_resources, init_registry, []}},
    {ok, {#{strategy => one_for_one, intensity => 5, period => 10}, [Registry]}}.
