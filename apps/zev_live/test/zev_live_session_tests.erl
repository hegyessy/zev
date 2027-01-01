%% What an open stream costs the session store while nothing happens, and
%% what ends it. Each test opens a real stream through a loopback listener.
-module(zev_live_session_tests).
-behaviour(zev_live).
-include_lib("eunit/include/eunit.hrl").
-export([mount/1, render/1]).
%% This module is also a session store that reports each load to the test.
-export([request/2]).

-define(ORIGIN, ~"https://app.test").
%% One check a second, plus room for a busy machine.
-define(CHECK_MS, 3500).

mount(#{live := #{connected := Connected}, state := #{test := Test}}) ->
    case Connected of
        true -> Test ! {mounted, self()};
        false -> ok
    end,
    {ok, ~"session-open"}.
render(Text) -> Text.

request({Test, Store}, Operation) ->
    case Operation of
        {load, _} -> Test ! {load, self()};
        _ -> ok
    end,
    zev_session_memory:request(Store, Operation).

%% The stream pings after a heartbeat that found nothing to send. Compare
%% loads with those heartbeats, not with elapsed time.
idle_stream_loads_the_session_once_per_heartbeat_test_() ->
    {timeout, 30, fun() -> with_stream(#{}, fun(#{worker := Worker} = Opened) ->
        Idle = pings(Opened, 1),
        flush(),
        Read = pings(Idle, 4),
        Heartbeats = count_pings(Read) - count_pings(Idle),
        Seen = drain(),
        Stream = [load || {load, Pid} <- Seen, Pid =/= Worker],
        %% A heartbeat loads before it pings. Its load can precede the flush,
        %% and the next heartbeat's load can arrive before its ping is read.
        ?assert(length(Stream) >= Heartbeats - 1),
        ?assert(length(Stream) =< Heartbeats + 1),
        %% The component's own check also loads once, then asks its `authorize`.
        Checks = [Kind || {Kind, Pid} <- Seen, Pid =:= Worker],
        ?assert(lists:member(load, Checks)),
        ?assertEqual([], consecutive(load, Checks))
    end) end}.

one_stream_check_is_one_load_test() -> with_app(#{}, fun(App) ->
    Browser = browser(App),
    #{status := 200, stream := #{authorize := Authorize}} = connect(App, Browser),
    flush(),
    ?assert(Authorize()),
    ?assertEqual([{load, self()}], drain())
end).

connect_requires_the_stored_session_test() -> with_app(#{}, fun(App) ->
    Browser = browser(App),
    ?assertMatch(#{status := 403}, connect(App, Browser#{cookie => <<>>})),
    ?assertMatch(#{status := 403}, connect(App, (browser(App))#{token => maps:get(token, Browser)})),
    ?assertMatch(#{status := 200, stream := _}, connect(App, Browser)),
    ?assertMatch(#{status := 200}, post(App, ~"/logout", Browser)),
    ?assertMatch(#{status := 403}, connect(App, Browser))
end).

sign_out_ends_the_stream_test_() ->
    {timeout, 30, fun() -> with_stream(#{}, fun(#{app := App, browser := Browser} = Opened) ->
        Idle = pings(Opened, 1),
        ?assertMatch(#{status := 200}, post(App, ~"/logout", Browser)),
        ended(Idle, ?CHECK_MS),
        ?assertMatch(#{status := 403}, connect(App, Browser))
    end) end}.

renewal_ends_the_stream_test_() ->
    {timeout, 30, fun() -> with_stream(#{}, fun(#{app := App, browser := Browser} = Opened) ->
        Idle = pings(Opened, 1),
        #{status := 200, cookies := Cookies} = post(App, ~"/login", Browser),
        ended(Idle, ?CHECK_MS),
        %% The renewed session is a different one. The old credentials are gone.
        ?assertMatch(#{status := 403}, connect(App, Browser)),
        Renewed = browser(App, cookie(Cookies)),
        ?assertMatch(#{status := 200, stream := _}, connect(App, Renewed))
    end) end}.

%% The checks read the session without extending its idle lifetime, or an
%% open stream would keep an abandoned session alive.
expiry_ends_the_stream_test_() ->
    Idle = 1500,
    {timeout, 30, fun() ->
        with_stream(#{idle_timeout_ms => Idle}, fun(#{started := Started} = Opened) ->
            ended(Opened, Idle + ?CHECK_MS),
            %% Not sooner: the session did not exist before the test started.
            ?assert(erlang:monotonic_time(millisecond) - Started >= Idle)
        end)
    end}.

with_app(StoreOptions, Fun) ->
    {ok, _} = application:ensure_all_started(zev_live),
    {ok, Store} = zev_session_memory:start_link(StoreOptions),
    Test = self(),
    Session = zev_session:middleware(#{store => {?MODULE, {Test, Store}},
        namespace => ~"live", origin => ?ORIGIN}),
    Assign = fun(Ctx, Next) -> Next(zev_http:assign(test, Test, Ctx)) end,
    Allowed = fun(_) -> Test ! {component, self()}, true end,
    Page = fun(Ctx) -> zev_http:html(zev_live:component(Ctx)) end,
    Routes = zev_live:components(#{~"main" => #{module => ?MODULE, authorize => Allowed}},
        [{get, ~"/page", Page}]),
    Logout = {post, ~"/logout", fun(_) -> zev_session:clear(zev_http:text(~"Signed out")) end},
    Login = {post, ~"/login", fun(_) -> zev_session:renew(#{user => ~"ada"}, zev_http:text(~"Signed in")) end},
    App = zev_web:compile(zev_web:group([Session, zev_csrf:middleware(), Assign], [Logout, Login | Routes])),
    try Fun(App)
    after gen_server:stop(Store) end.

%% Opens the stream as a browser would and waits for the component to mount.
with_stream(StoreOptions, Fun) -> with_app(StoreOptions, fun(App) ->
    {ok, _} = zev_cowboy:start(?MODULE, App, #{port => 0}),
    try
        {_, Port} = zev_cowboy:addr(?MODULE),
        Started = erlang:monotonic_time(millisecond),
        #{cookie := Cookie, token := Token} = Browser = browser(App),
        Body = connect_body(),
        {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 1000),
        try
            %% Without keep-alive, the end of the stream closes the socket.
            ok = gen_tcp:send(Socket, [~"POST /page HTTP/1.1\r\nhost: app.test\r\nconnection: close\r\n",
                ~"accept: text/event-stream\r\ncookie: ", Cookie, ~"\r\norigin: ", ?ORIGIN,
                ~"\r\nx-csrf-token: ", Token, ~"\r\nx-zev-live: components\r\n",
                ~"content-type: application/json\r\ncontent-length: ",
                integer_to_binary(byte_size(Body)), ~"\r\n\r\n", Body]),
            Worker = receive {mounted, Pid} -> Pid after 5000 -> error(component_not_mounted) end,
            Opened = until(#{socket => Socket, read => <<>>}, ~"session-open"),
            Fun(Opened#{app => App, browser => Browser, worker => Worker, started => Started})
        after gen_tcp:close(Socket) end
    after zev_cowboy:stop(?MODULE) end
end).

browser(App) -> browser(App, <<>>).
browser(App, Cookie) ->
    Response = zev_web:handle(App, zev_web:request(get, ~"/page", #{headers => #{~"cookie" => Cookie}})),
    #{status := 200, body := Body} = Response,
    {match, [Token]} = re:run(iolist_to_binary(Body), ~B/data-zev-csrf="([A-F0-9]+)"/,
        [{capture, [1], binary}]),
    Current = case maps:get(cookies, Response, #{}) of
        Cookies when map_size(Cookies) =:= 1 -> cookie(Cookies);
        _ -> Cookie
    end,
    #{token => Token, cookie => Current}.

cookie(Cookies) ->
    [{Name, {Value, _}}] = maps:to_list(Cookies),
    <<Name/binary, "=", Value/binary>>.

connect(App, Browser) -> post(App, ~"/page", Browser, connect_body()).
connect_body() ->
    iolist_to_binary(json:encode(#{op => ~"connect", document => ~"page", regions => [~"main"]})).

post(App, Path, Browser) -> post(App, Path, Browser, <<>>).
post(App, Path, #{cookie := Cookie, token := Token}, Body) ->
    zev_web:handle(App, zev_web:request(post, Path, #{body => Body, headers => #{
        ~"cookie" => Cookie, ~"origin" => ?ORIGIN, ~"x-csrf-token" => Token,
        ~"accept" => ~"text/event-stream", ~"x-zev-live" => ~"components",
        ~"content-type" => ~"application/json"}})).

%% Reads until the stream has pinged N more times.
pings(Stream, N) -> pings_to(Stream, count_pings(Stream) + N).
pings_to(Stream, Total) ->
    case count_pings(Stream) >= Total of
        true -> Stream;
        false -> pings_to(more(Stream, ?CHECK_MS), Total)
    end.
count_pings(#{read := Read}) -> length(binary:matches(Read, ~": ping")).

until(#{read := Read} = Stream, Text) ->
    case binary:match(Read, Text) of
        nomatch -> until(more(Stream, ?CHECK_MS), Text);
        _ -> Stream
    end.

more(#{socket := Socket, read := Read} = Stream, Timeout) ->
    {ok, Data} = gen_tcp:recv(Socket, 0, Timeout),
    Stream#{read := <<Read/binary, Data/binary>>}.

%% The client is told that access ended, and the connection closes, in time.
ended(#{socket := Socket, read := Read}, Timeout) ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    ?assertEqual(nomatch, binary:match(Read, ~"zev-ended")),
    Rest = through_close(Socket, Deadline, <<>>),
    ?assertNotEqual(nomatch, binary:match(Rest, ~"event: zev-ended")).

through_close(Socket, Deadline, Read) ->
    case gen_tcp:recv(Socket, 0, max(0, Deadline - erlang:monotonic_time(millisecond))) of
        {ok, Data} -> through_close(Socket, Deadline, <<Read/binary, Data/binary>>);
        {error, closed} -> Read;
        {error, timeout} -> error({stream_still_open, Read})
    end.

flush() -> _ = drain(), ok.
drain() ->
    receive
        {Kind, _} = Seen when Kind =:= load; Kind =:= component -> [Seen | drain()]
    after 0 -> []
    end.

consecutive(Kind, [Kind, Kind | _] = Kinds) -> [Kind | consecutive(Kind, tl(Kinds))];
consecutive(Kind, [_ | Kinds]) -> consecutive(Kind, Kinds);
consecutive(_, []) -> [].
