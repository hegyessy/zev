%% Another connection holds a lock on the same SQLite file. Each call waits
%% out the 500 ms busy timeout, reports busy and leaves the store usable.
-module(zev_sqlite_tests).
-export([schema/0]).
-include_lib("eunit/include/eunit.hrl").

-define(BUSY, "Database busy. Stop other database users before retrying.").

%% A table the database does not have yet, so setup has a step to apply.
schema() -> #{table => busy_notes, fields => #{body => text}}.

pending() -> [?MODULE | library:models()].

with_database(Test) ->
    File = filename:join(os:getenv("TMPDIR", "/tmp"), binary:encode_hex(crypto:strong_rand_bytes(12))),
    try
        {ok, S} = zev_store:open(File, library:models()),
        ok = zev_store:migrate(S),
        ok = zev_store:close(S),
        Test(unicode:characters_to_list(File))
    after file:delete(File)
    end.

%% No reader or writer gets past an exclusive lock.
exclusive(File, Test) ->
    {ok, Db} = esqlite3:open(File),
    ok = esqlite3:exec(Db, "BEGIN EXCLUSIVE"),
    try Test() after esqlite3:close(Db) end.

%% A fresh connection fails while preparing its first statement. One that
%% has already read the schema fails later, while stepping.
schema_test_() ->
    [{Name, {timeout, 30, fun() -> with_database(fun(File) -> schema_busy(File, Used) end) end}}
     || {Name, Used} <- [{"fresh connection", false}, {"used connection", true}]].

schema_busy(File, Used) ->
    {ok, S} = zev_store:open(File, pending()),
    Plan = {ok, [{create, busy_notes}]},
    [?assertEqual(Plan, zev_store:plan(S)) || Used],
    exclusive(File, fun() ->
        ?assertEqual({error, busy}, zev_store:plan(S)),
        ?assertEqual({error, busy}, zev_inspect:drift(S)),
        ?assertEqual({error, busy}, zev_store:migrate(S)),
        ?assertEqual({error, busy}, zev_store:all(S, library_book)),
        ?assertThrow({database_error, ?BUSY},
            zev_store:maintenance(status, #{models => pending(), database => File}, #{}))
    end),
    %% The caller is linked to the store. Both survived, and nothing changed.
    ?assertEqual(Plan, zev_store:plan(S)),
    ?assertEqual(ok, zev_store:migrate(S)),
    ?assertEqual({ok, []}, zev_store:all(S, ?MODULE)),
    ?assertEqual(ok, zev_store:close(S)).

%% The application is still running and holds the write lock while an
%% operator applies a pending change, as `zev db setup --offline` does.
setup_test_() ->
    {timeout, 30, fun() -> with_database(fun(File) ->
        Parent = self(),
        Writer = spawn_link(fun() ->
            {ok, App} = zev_store:open(File, library:models()),
            zev_store:transaction(App, fun(Tx) ->
                {ok, _} = zev_store:create(Tx, library_member, #{name => ~"Ada"}),
                Parent ! {held, self()},
                receive release -> ok end
            end),
            ok = zev_store:close(App),
            Parent ! {released, self()}
        end),
        receive {held, Writer} -> ok after 5000 -> error(timeout) end,
        {ok, S} = zev_store:open(File, pending()),
        %% A reader can still plan. Applying the plan needs the write lock.
        ?assertEqual({ok, [{create, busy_notes}]}, zev_store:plan(S)),
        ?assertEqual({error, busy}, zev_store:migrate(S)),
        Setup = fun() -> zev_store:maintenance(setup, #{models => pending(), database => File}, #{}) end,
        ?assertThrow({database_error, ?BUSY}, Setup()),
        Writer ! release,
        receive {released, Writer} -> ok after 5000 -> error(timeout) end,
        ?assertEqual(ok, Setup()),
        ?assertEqual({ok, []}, zev_store:plan(S)),
        ?assertMatch({ok, [#{name := ~"Ada"}]}, zev_store:all(S, library_member)),
        ?assertEqual(ok, zev_store:close(S))
    end) end}.

%% Hold a snapshot read open in another process. Its shared lock lets a
%% writer begin and write, then refuses the exclusive lock at COMMIT.
reader(Snapshot) ->
    Parent = self(),
    Pid = spawn_link(fun() ->
        ok = Snapshot(fun(View) ->
            {ok, _} = zev_store:all(View, library_member),
            Parent ! {reading, self()},
            receive finish -> ok end
        end),
        Parent ! {finished, self()}
    end),
    receive {reading, Pid} -> Pid after 5000 -> error(timeout) end.

finish(Pid) ->
    Pid ! finish,
    receive {finished, Pid} -> ok after 5000 -> error(timeout) end.

ada(Tx) -> zev_store:create(Tx, library_member, #{name => ~"Ada"}).

commit_test_() ->
    {timeout, 30, fun() -> with_database(fun(File) ->
        {ok, A} = zev_store:open(File, library:models()),
        {ok, B} = zev_store:open(File, library:models()),
        Reader = reader(fun(Hold) -> zev_store:snapshot(B, Hold) end),
        ?assertEqual({error, busy}, zev_store:transaction(A, fun ada/1)),
        %% The same store answers the next call, and the write is gone.
        ?assertEqual({ok, []}, zev_store:all(A, library_member)),
        ?assertEqual({error, busy}, zev_store:transaction(A, fun ada/1)),
        finish(Reader),
        ?assertEqual({ok, []}, zev_store:all(B, library_member)),
        ?assertMatch({ok, #{name := ~"Ada"}}, zev_store:transaction(A, fun ada/1)),
        ?assertMatch({ok, [#{name := ~"Ada"}]}, zev_store:all(B, library_member)),
        [?assertEqual(ok, zev_store:close(S)) || S <- [A, B]]
    end) end}.

pooled_commit_test_() ->
    {timeout, 30, fun() -> with_database(fun(File) ->
        {ok, Pool} = zev_pool:start_link(?MODULE, fun() ->
            #{models => library:models(), database => File, size => 2}
        end),
        try
            ok = idle(2, 300),
            Run = fun(Fun) -> zev_pool:run(?MODULE, Fun) end,
            Reader = reader(fun(Hold) -> Run(fun(S) -> zev_store:snapshot(S, Hold) end) end),
            ?assertEqual({error, busy}, Run(fun(S) -> zev_store:transaction(S, fun ada/1) end)),
            %% The pool got its connection back instead of replacing it.
            ?assertEqual({ok, #{idle => 1, borrowed => 1}}, zev_pool:status(?MODULE)),
            ?assertEqual({ok, []}, Run(fun(S) -> zev_store:all(S, library_member) end)),
            finish(Reader),
            ?assertEqual({ok, #{idle => 2, borrowed => 0}}, zev_pool:status(?MODULE)),
            ?assertMatch({ok, #{name := ~"Ada"}}, Run(fun(S) -> zev_store:transaction(S, fun ada/1) end))
        after gen_server:stop(Pool)
        end
    end) end}.

idle(Count, Left) ->
    case zev_pool:status(?MODULE) of
        {ok, #{idle := Count}} -> ok;
        _ when Left > 0 -> timer:sleep(10), idle(Count, Left - 1)
    end.

%% If the rollback after a busy COMMIT fails too, the store cannot say what
%% happened. It reports the uncertain result and retires the connection.
uncertain_rollback_test() ->
    with_database(fun(File) ->
        {ok, S} = zev_store:open(zev_lost_reply, {zev_sqlite, File, busy_then_lost}, library:models()),
        ?assertEqual({error, unavailable}, zev_store:transaction(S, fun ada/1)),
        ?assertEqual({error, unavailable}, zev_store:all(S, library_member)),
        ?assertNot(is_process_alive(element(1, S)))
    end).

seed_commit_and_rollback_test() -> with_database(fun(File) ->
    Options = #{models => library:models(), database => File},
    Add = fun(S) -> zev_store:create(S, library_member, #{name => ~"Ada"}) end,
    Abort = fun(S) -> {ok, _} = Add(S), {error, declined} end,
    ?assertThrow({database_error, _}, zev_store:maintenance(seed, Options#{seed => Abort}, #{})),
    ok = zev_store:maintenance(seed, Options#{seed => Add}, #{}),
    {ok, Db} = zev_store:open(File, library:models()),
    try ?assertMatch({ok, [#{name := ~"Ada"}]}, zev_store:all(Db, library_member))
    after zev_store:close(Db) end
end).

uri_filename_test() ->
    lists:foreach(fun(File) ->
        ?assertEqual({error, invalid_filename}, zev_store:open(File, library:models())),
        ?assertThrow({database_error, _}, zev_store:maintenance(status,
            #{models => library:models(), database => File}, #{}))
    end, ["file:x?mode=memory", ~"file::memory:", [~"file", ":test"]]),
    {ok, S} = zev_store:open(~":memory:", library:models()),
    ok = zev_store:close(S).
