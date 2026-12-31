%% Browser-test server: production middleware, no test-only validation bypass.
-module(zev_session_browser_fixture).
-export([start/3, start_https/3]).

start(Port, AllowedPort, HostilePort) ->
    {ok, _} = application:ensure_all_started(zev),
    {ok, _} = zev_session_memory:start_link(#{name => zev_browser_sessions}),
    Origin = origin(Port), Allowed = origin(AllowedPort),
    Cors = zev_cors:middleware(#{origins => [Allowed], credentials => true}),
    Session = zev_session:middleware(#{store => {zev_session_memory, zev_browser_sessions},
        namespace => <<"browser">>, origin => Origin, development_http => true, errors => json}),
    Csrf = zev_csrf:middleware(#{origins => [Allowed], errors => json}),
    App = zev_web:compile([
        {get, <<"/api/session">>, fun(Ctx) -> zev_http:json(#{csrf => zev_session:token(Ctx),
            team => zev_session:get(team, Ctx, <<"Design">>)}) end},
        {post, <<"/api/preferences">>, fun(#{request := #{body := Body}}) ->
            #{<<"team">> := Team} = json:decode(Body),
            zev_session:put(team, Team, zev_http:json(#{team => Team})) end},
        {post, <<"/api/renew">>, fun(_) -> zev_session:renew(#{team => <<"Renewed">>}, zev_http:json(#{})) end},
        {post, <<"/api/reset">>, fun(_) -> zev_session:clear(zev_http:json(#{})) end},
        {post, <<"/api/crash">>, fun(_) -> error(private_exception_data) end}
    ], [Cors, Session, Csrf]),
    {ok, _} = zev_cowboy:start(zev_browser_api, App, #{port => Port}),
    Page = zev_web:compile([{get, <<"/">>, fun(_) -> zev_http:html(<<"<!doctype html><title>Browser test</title>">>) end}]),
    {ok, _} = zev_cowboy:start(zev_browser_allowed, Page, #{port => AllowedPort}),
    {ok, _} = zev_cowboy:start(zev_browser_hostile, Page, #{port => HostilePort}),
    io:format("SESSION_TEST_READY~n"),
    receive stop -> ok end.
origin(Port) -> <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>.

%% The disposable test proxy terminates TLS; Cowboy stays on loopback HTTP,
%% exactly as it does behind a separately configured deployment proxy.
start_https(Port, PublicPort, SmallPort) ->
    {ok, _} = application:ensure_all_started(zev),
    {ok, Store} = zev_session_memory:start_link(#{}),
    Origin = https_origin(<<"api.zev.test">>, PublicPort),
    Allowed = [https_origin(Host, PublicPort) ||
        Host <- [<<"app.zev.test">>, <<"allowed.external.test">>]],
    Routes = lists:append([https_routes(Mode, Store, Origin, Allowed) || Mode <- [lax, strict, none]]),
    CorsOptions = #{origins => Allowed, credentials => true},
    Cors = zev_cors:middleware(CorsOptions),
    Stats = {get, <<"/test/stats">>, fun(_) ->
        zev_http:json(#{sessions => map_size(maps:get(rows, sys:get_state(Store)))}) end},
    App = zev_web:compile([Stats | Routes], [zev_request_log:middleware(), Cors]),
    EarlyHeaders = zev_cors:early_error_headers(CorsOptions),
    {ok, _} = zev_cowboy:start(zev_browser_https, App,
        #{port => Port, early_error_headers => EarlyHeaders}),
    {ok, _} = zev_cowboy:start(zev_browser_https_small, App,
        #{port => SmallPort, max_body_bytes => 8, body_timeout_ms => 150,
          early_error_headers => EarlyHeaders}),
    io:format("SESSION_HTTPS_READY~n"),
    receive stop -> ok end.

https_origin(Host, Port) -> <<"https://", Host/binary, ":", (integer_to_binary(Port))/binary>>.

https_routes(Mode, Store, Origin, Allowed) ->
    Name = atom_to_binary(Mode),
    Session = zev_session:middleware(#{store => {zev_session_memory, Store},
        namespace => <<"https_", Name/binary>>, origin => Origin, same_site => Mode, errors => json}),
    Csrf = zev_csrf:middleware(#{origins => Allowed, errors => json}),
    Handlers = [
        {get, <<"/api/session">>, fun(Ctx) -> zev_http:json(#{csrf => zev_session:token(Ctx),
            team => zev_session:get(team, Ctx, <<"Design">>)}) end},
        {post, <<"/api/preferences">>, fun(Ctx) ->
            #{request := #{body := Body}, state := State} = Ctx,
            Fields = case maps:find(form, State) of
                {ok, Form} -> Form;
                error -> json:decode(Body)
            end,
            Team = maps:get(<<"team">>, Fields),
            zev_session:put(team, Team, zev_http:json(#{team => Team})) end},
        {post, <<"/api/renew">>, fun(_) -> zev_session:renew(#{team => <<"Renewed">>}, zev_http:json(#{})) end},
        {post, <<"/api/reset">>, fun(_) -> zev_session:clear(zev_http:json(#{})) end},
        {post, <<"/api/crash">>, fun(Ctx) -> error({private_context, Ctx}) end},
        {get, <<"/form">>, fun(Ctx) ->
            Token = zev_session:token(Ctx),
            Team = zev_view:escape(zev_session:get(team, Ctx, <<"Design">>)),
            zev_http:html([<<"<!doctype html><title>HTTPS session form</title><p id=team>">>, Team,
                <<"</p><form method=post action='/">>, Name, <<"/api/preferences'>",
                  "<input type=hidden name=csrf value='">>, Token, <<"'>",
                  "<label>Team <input name=team value=Research></label>",
                  "<button>Save preference</button></form>">>]) end}
    ],
    Normal = [{Method, <<"/", Name/binary, Path/binary>>, [Session, Csrf], Handler} ||
        {Method, Path, Handler} <- Handlers],
    %% Deliberately absent store tests the real sanitized 503 response and CORS.
    Unavailable = zev_session:middleware(#{store => {zev_session_memory, zev_missing_https_store},
        namespace => <<"https_", Name/binary>>, origin => Origin, errors => json}),
    Normal ++ [{get, <<"/", Name/binary, "/api/unavailable">>, [Unavailable, Csrf],
        fun(_) -> zev_session:ensure(zev_http:json(#{})) end}].
