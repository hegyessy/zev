%% Simulate losing the connection on either side of a real commit. The
%% store retires the connection. Closing an unfinished transaction aborts it.
-module(zev_lost_reply).
-moduledoc false.
-behaviour(zev_store_adapter).
-compile(warn_missing_doc).
-export([open/1, close/1, plan/2, migrate/2, begin_tx/1, commit/1, rollback/1, execute/4]).

-doc false.
open({Adapter, Options, When}) ->
    maybe
        {ok, Db} ?= Adapter:open(Options),
        {ok, {Adapter, Db, When}}
    end.
-doc false.
close({A, Db, _}) -> A:close(Db).
-doc false.
plan({A, Db, _}, Models) -> A:plan(Db, Models).
-doc false.
migrate({A, Db, _}, Models) -> A:migrate(Db, Models).
-doc false.
begin_tx({A, Db, _}) -> A:begin_tx(Db).
-doc false.
rollback({A, Db, busy_then_lost}) ->
    ok = A:rollback(Db),
    {error, unavailable};
rollback({A, Db, _}) -> A:rollback(Db).
-doc false.
execute({A, Db, _}, Spec, Op, Mode) -> A:execute(Db, Spec, Op, Mode).
-doc false.
%% The lock is refused at commit, then the reply to the rollback is lost.
commit({_, _, busy_then_lost}) -> {error, busy};
commit({_, _, before_commit}) -> {error, unavailable};
commit({A, Db, after_commit}) ->
    ok = A:commit(Db),
    {error, unavailable}.
