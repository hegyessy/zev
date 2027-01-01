-module(zev_websocket_consumer_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

socket_test() ->
    {ok, Started} = application:ensure_all_started(zev_websocket),
    try
        #{~"zev-socket.js" := Module} = zev_websocket:assets(),
        ok = file:write_file("zev-socket.mjs", Module),
        ets:new(counter, [named_table, public]),
        true = ets:insert(counter, {~"visits", 0}),
        Dispatch = cowboy_router:compile([{'_', [
            {"/v1", zev_websocket, zev_websocket:options(#{handler => counter})}
        ]}]),
        {ok, _} = cowboy:start_clear(counter, [{ip, {127,0,0,1}}, {port, 0}],
            #{env => #{dispatch => Dispatch}}),
        try
            Port = integer_to_list(ranch:get_port(counter)),
            Client = open_port({spawn_executable, os:find_executable("node")},
                [exit_status, {args, ["client.mjs", Port]}]),
            receive {Client, {exit_status, Status}} -> ?assertEqual(0, Status) end
        after
            ok = cowboy:stop_listener(counter)
        end
    after
        lists:foreach(fun application:stop/1, lists:reverse(Started))
    end.
