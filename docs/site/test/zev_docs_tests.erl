-module(zev_docs_tests).
-include_lib("eunit/include/eunit.hrl").

supervised_listener_lifecycle_test() ->
    with_env("PORT", "0", fun() ->
        {ok, _} = application:ensure_all_started(zev_docs),
        Port = zev:port(zev_docs),
        try
            {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 1000),
            try
                ok = gen_tcp:send(Socket, <<"GET /health HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n">>),
                {ok, Response} = gen_tcp:recv(Socket, 0, 1000),
                ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Response)
            after gen_tcp:close(Socket)
            end
        after application:stop(zev_docs)
        end,
        ?assertMatch({error, econnrefused},
            gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 1000))
    end).

with_env(Name, Value, Fun) ->
    Previous = os:getenv(Name),
    set_env(Name, Value),
    try Fun() after set_env(Name, Previous) end.

set_env(Name, false) -> os:unsetenv(Name);
set_env(Name, Value) -> os:putenv(Name, Value).
