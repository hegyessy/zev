%% Run in a fresh VM.
-module(page_profile).
-export([run/0, routes/0]).

routes() ->
    zev_web:group([zev:browser()], [zev:get(~"/teams/:team", ~"form")]).

run() ->
    logger:set_primary_config(level, warning),
    {ok, _} = application:ensure_all_started(zev),
    {ok, _} = application:ensure_all_started(zev_session),
    Docs = zev:compile(zev_docs, #{port => 0}),
    measure(docs, Docs, zev_web:request(get, ~"/docs/routing")),
    {ok, Store} = zev_session_memory:start_link(#{}),
    try
        Origin = ~"https://app.test",
        Form = bbmustache:parse_binary(~"""
            <form action="/teams/{{params.team}}" method="post">
              <input type="hidden" name="csrf" value="{{state.csrf}}">
              <label>Name <input name="name"></label>
              <button>Join {{params.team}}</button>
            </form>
            """),
        Layout = bbmustache:parse_binary(~"{{{head}}}<main>{{{content}}}</main>"),
        Templates = #{~"form" => Form, ~"layout" => Layout},
        Options = #{static => false, views => #{layout => ~"layout",
            engines => #{mustache => {zev_mustache, #{templates => Templates}}}},
            sessions => #{origin => Origin, store => {zev_session_memory, Store}}},
        App = zev:compile(?MODULE, Options),
        Path = ~"/teams/blue",
        {#{status := 200}, Client} = zev_test:get(zev_test:new(App, Origin), Path),
        [{Key, Value}] = maps:to_list(zev_test:cookies(Client)),
        Req = zev_web:request(get, Path, #{headers => #{~"cookie" => <<Key/binary, "=", Value/binary>>}}),
        measure(form, App, Req)
    after gen_server:stop(Store) end.

measure(Name, App, Req) ->
    Get = fun() -> #{status := 200} = zev_web:handle(App, Req) end,
    #{body := Body} = Get(),
    io:format("~p ~p bytes~n", [Name, iolist_size(Body)]),
    repeat(100, Get),
    Samples = [begin erlang:garbage_collect(), times(300, Get, []) end || _ <- lists:seq(1, 7)],
    Means = lists:sort([lists:sum(S) / length(S) || S <- Samples]),
    Sorted = lists:sort(lists:append(Samples)),
    Percentiles = [lists:nth(ceil(length(Sorted) * P / 100), Sorted) || P <- [50, 95, 99]],
    io:format("batch means ~p~np50/p95/p99 ~p~n", [Means, Percentiles]),
    {ok, Report} = tprof:profile(fun() -> repeat(200, Get) end,
       #{type => call_time, pattern => [{zev_web, handle, 2}, {zev_http, validate, 1}],
         report => return}),
    io:format("~p~n", [Report]).

repeat(0, _) -> ok;
repeat(N, Get) -> Get(), repeat(N-1, Get).
times(0, _, Acc) -> Acc;
times(N, Get, Acc) ->
    {Nanos, _} = timer:tc(Get, nanosecond),
    times(N - 1, Get, [Nanos / 1000 | Acc]).
