%% Application packaged by scripts/test_postgres, using the canonical guide.
-module(zev_postgres_release_probe).
-behaviour(application).
-behaviour(supervisor).
-export([start/2, stop/1, init/1]).
start(_, _) ->
    Phase = os:getenv("ZEV_PG_RELEASE_PHASE"),
    case Phase of
        "write" -> prepare();
        "read" -> ok
    end,
    {ok, Pid} = supervisor:start_link({local, ?MODULE}, ?MODULE, []),
    try
        ready(100),
        case Phase of
            "write" ->
                guide_operations(),
                {ok, _} = zev_pool:run(members, fun(S) ->
                    zev_store:create(S, zev_postgres_example, #{name => ~"Survives relocation"})
                end);
            "read" ->
                {ok, [#{name := ~"Survives relocation"}]} = zev_pool:run(members, fun(S) ->
                    zev_store:all(S, zev_postgres_example)
                end)
        end,
        ok = file:write_file(os:getenv("ZEV_PG_RELEASE_MARKER"), ~"passed"),
        {ok, Pid}
    catch Class:Reason:Stack -> exit(Pid, shutdown), erlang:raise(Class, Reason, Stack) end.
stop(_) -> ok.
init([]) ->
    {ok, {#{strategy => one_for_one, intensity => 3, period => 5},
        [zev_pool:child_spec(members, zev_postgres_example:options())]}}.

prepare() ->
    #{database := Database, models := Models} = zev_postgres_example:options(),
    #{connection := #{ssl_opts := TLS} = Connection} = Database,
    WrongCA = lists:keyreplace(cacertfile, 1, TLS, {cacertfile, os:getenv("ZEV_PG_WRONG_CA")}),
    Untrusted = Database#{connection := Connection#{ssl_opts := WrongCA}},
    {error, unavailable} = zev_store:open(zev_postgres, Untrusted, Models),
    {ok, S} = zev_store:open(zev_postgres, Database#{statement_timeout_ms => 120000}, Models),
    try
        {ok, [{create, members}]} = zev_store:plan(S),
        ok = zev_store:migrate(S),
        {ok, [{~"2min"}]} = zev_store:transaction(S, fun(Tx) ->
            zev_sql:select(Tx, ~"SELECT current_setting('statement_timeout')", [])
        end)
    after zev_store:close(S) end.

ready(N) when N > 0 ->
    case zev_pool:status(members) of
        {ok, #{idle := 4}} -> ok;
        _ -> timer:sleep(100),ready(N-1)
    end;
ready(0) -> error(pool_not_ready).

guide_operations() ->
    {ok, Bytes} = file:read_file(filename:join(code:priv_dir(postgres_consumer), "operations.txt")),
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Bytes)),
    {ok, Expressions} = erl_parse:parse_exprs(Tokens),
    {value, ok, _} = erl_eval:exprs(Expressions, erl_eval:new_bindings()),
    ok.
