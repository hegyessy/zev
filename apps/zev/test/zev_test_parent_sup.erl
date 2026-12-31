-module(zev_test_parent_sup).
-behaviour(supervisor).
-export([start_link/0, init/1]).
start_link() -> supervisor:start_link(?MODULE, []).
init([]) ->
    {ok, {#{strategy => one_for_one}, [zev:child_spec(zev_test_hello_app, #{port => 0})]}}.
