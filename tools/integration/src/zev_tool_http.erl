%% Each named httpc profile has its own session cookies and connections.
-module(zev_tool_http).
-export([open/1, close/1, request/4, get/2, post_form/5, free_port/0]).

open(Profile) ->
    {ok, _} = application:ensure_all_started(inets),
    {ok, Client} = inets:start(httpc, [{profile, Profile}]),
    unlink(Client),
    Owner = self(),
    spawn(fun() ->
        OwnerRef = monitor(process, Owner), ClientRef = monitor(process, Client),
        receive
            {'DOWN', OwnerRef, process, _, _} -> inets:stop(httpc, Client);
            {'DOWN', ClientRef, process, _, _} -> ok
        end
    end),
    ok = httpc:set_options([{cookies, enabled}], Client),
    {ok, [{cookies, enabled}]} = httpc:get_options([cookies], Client),
    Client.

close(Client) -> inets:stop(httpc, Client).

%% Return error responses and encoded wire bytes without hiding either.
request(Client, Method, Request, Options) ->
    Defaults = #{timeout => 1000, connect_timeout => 1000, autoredirect => false},
    Settings = maps:merge(Defaults, maps:from_list(Options)),
    Result = httpc:request(Method, Request, maps:to_list(Settings), [{body_format, binary}], Client),
    case {maps:get(autoredirect, Settings), Result} of
        {false, {ok, {_, Headers, _}}} ->
            %% httpc stores response cookies by cast from another process.
            %% Store them from this caller and use a call as an ordering barrier.
            %% For redirects, only httpc knows the final URL and cookie scope.
            Url = element(1, Request),
            ok = httpc:store_cookies(Headers, Url, Client),
            {ok, [{cookies, _}]} = httpc:get_options([cookies], Client);
        _ -> ok
    end,
    Result.

%% Readiness probes use an empty body on failure. Close connections so restarts
%% are probed with a fresh connection; request/4 retains status and headers.
get(Client, Url) ->
    case request(Client, get, {Url, [{"connection", "close"}]}, [{autoredirect, true}]) of
        {ok, {{_, Status, _}, _, Body}} when Status >= 200, Status < 300 -> Body;
        _ -> <<>>
    end.

post_form(Client, Url, Fields, Headers, Options) ->
    request(Client, post, {Url, Headers, "application/x-www-form-urlencoded",
        uri_string:compose_query(Fields)}, Options).

%% CLI startup must retain a selected port; close the temporary reservation.
free_port() ->
    {ok, Socket} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, {_, Port}} = inet:sockname(Socket),
    ok = gen_tcp:close(Socket),
    Port.
