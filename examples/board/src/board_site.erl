%% Single-node service. Only a trusted TLS terminator may reach the listener.
-module(board_site).
-moduledoc false.
-behaviour(supervisor).
-export([install/0, serve/0, init/1, pool/0, run/1, ready/0, status/0]).

install() ->
    prepare(),
    #{adapter := Adapter, database := Db} = pool(),
    ok = board_store:install(Adapter, Db),
    ok = zev_session_mnesia:install(sessions()),
    ok = application:stop(mnesia).

serve() ->
    prepare(),
    {ok, _} = application:ensure_all_started(zev_session_mnesia),
    {ok, _} = application:ensure_all_started(zev_websocket),
    {ok, _} = application:ensure_all_started(zev_web),
    ok = mnesia:wait_for_tables([board_sessions], 10000),
    {ok, Pid} = supervisor:start_link(?MODULE, []),
    Ref = monitor(process, Pid),
    receive {'DOWN', Ref, process, Pid, _} -> halt(1) end.

prepare() ->
    Dir = os:getenv("BOARD_DIR"),
    true = is_list(Dir) andalso filename:pathtype(Dir) =:= absolute
        andalso filelib:is_dir(filename:join(Dir, "credentials")),
    ok = application:set_env(mnesia, dir, filename:join(Dir, "sessions"), [{persistent, true}]),
    #{adapter := Adapter} = pool(),
    {ok, _} = application:ensure_all_started(Adapter).

sessions() -> #{table => board_sessions}.

%% Database selection is explicit. Read PostgreSQL options inside the
%% worker so credentials do not enter the supervisor child specification.
pool() ->
    Models = board_store:models(),
    case os:getenv("BOARD_DATABASE") of
        "sqlite" ->
            #{adapter => zev_sqlite, models => Models, size => 2,
              database => filename:join(os:getenv("BOARD_DIR"), "board.db")};
        "postgres" ->
            case file:consult(filename:join(os:getenv("BOARD_DIR"), "postgres.config")) of
                {ok, [#{connection := _, schema := _} = Db]} ->
                    #{adapter => zev_postgres, models => Models, size => 4, database => Db};
                _ -> error(invalid_database_settings)
            end;
        _ -> error(database_required)
    end.

init([]) ->
    Origin = list_to_binary(os:getenv("BOARD_ORIGIN")),
    <<"https://", _/binary>> = Origin,
    Port = list_to_integer(os:getenv("BOARD_PORT")),
    true = Port > 0 andalso Port < 65536,
    Limit = list_to_integer(os:getenv("BOARD_SOCKETS", "64")),
    true = Limit >= 2 andalso Limit =< 512,
    Writes = list_to_integer(os:getenv("BOARD_WRITES", "120")),
    true = Writes > 0 andalso Writes =< 10000,
    App = board_routes:compile(Origin),
    Listener = zev_cowboy:child_spec(board_listener, App,
        #{ip => {127,0,0,1}, port => Port, early_errors => json, max_body_bytes => 256, max_connections => 128}),
    %% Stop active sockets too if the process counting them goes down.
    {ok, {#{strategy => one_for_all, intensity => 4, period => 30}, [
        zev_session_mnesia:child_spec(sessions()),
        #{id => board_pool, start => {zev_pool, start_link, [board_pool, fun ?MODULE:pool/0]}},
        #{id => board_gate, start => {board_gate, start_link, [Limit, Writes]}},
        #{id => board_sync, start => {board_sync, start_link, []}},
        Listener
    ]}}.

run(Fun) ->
    try zev_pool:run(board_pool, #{wait => 500}, Fun)
    catch exit:_ -> {error, unavailable} end.

ready() ->
    try
        ok = run(fun board_store:probe/1),
        not_found = zev_session_mnesia:request(board_sessions, {load, {~"probe", <<0:256>>}}),
        true = filelib:is_dir(filename:join(os:getenv("BOARD_DIR"), "credentials")),
        true = is_pid(whereis(zev_events)),
        true
    catch _:_ -> false end.

%% Local operator call only. Do not expose identities, pool errors or settings.
status() ->
    Pool = case zev_pool:status(board_pool) of
        {ok, Counts} -> maps:with([idle, borrowed], Counts);
        _ -> unavailable
    end,
    #{ready => ready(), pool => Pool, admission => board_gate:status()}.
