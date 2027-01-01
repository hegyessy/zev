%% Connection settings hold credentials. A misspelled adapter or a driver
%% missing from the release must name the module and nothing else.
-module(zev_connection_tests).
-include_lib("eunit/include/eunit.hrl").
-behaviour(supervisor).
-export([init/1, log/2, driver_options/0]).

-define(PASSWORD, "zev-marker-0d9c51f2-never-log-this").

settings(Mode) ->
    #{connection => #{host => "127.0.0.1", port => 1, username => "app",
                      password => ?PASSWORD, database => "app"},
      schema => ~"app", fail => Mode, notify => self()}.

%% Search the raw term, including stack frame arguments and the variables
%% a fun has captured. No formatter can print more than this.
exposed(Term) ->
    binary:match(term_to_binary(Term), <<?PASSWORD>>) =/= nomatch.

%% What a single-line or JSON formatter could print, at unlimited depth.
printed(Term) ->
    string:find(io_lib:format("~0tp", [Term]), ?PASSWORD) =/= nomatch.

log(Event, #{config := Pid}) ->
    Pid ! {logged, Event},
    ok.

%% Collect every raw logger event, at every level, while Fun runs.
capture(Fun) ->
    #{level := Level} = logger:get_primary_config(),
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => self(), level => all}),
    ok = logger:set_primary_config(level, all),
    try
        Result = Fun(),
        timer:sleep(100),
        {Result, events()}
    after
        logger:set_primary_config(level, Level),
        logger:remove_handler(?MODULE)
    end.

events() ->
    receive {logged, Event} -> [Event | events()]
    after 0 -> []
    end.

attempts() ->
    receive {opening, _} -> 1 + attempts()
    after 0 -> 0
    end.

direct_test_() ->
    [{atom_to_list(Adapter) ++ " " ++ atom_to_list(Mode), fun() ->
        {Result, Events} = capture(fun() ->
            zev_store:open(Adapter, settings(Mode), library:models())
        end),
        ?assertEqual({error, Expected}, Result),
        ?assertNot(exposed(Result)),
        ?assertEqual([], [E || E <- Events, exposed(E)])
      end}
     || {Adapter, Mode, Expected} <- [
            {zev_postgrse, typo, {adapter_unavailable, zev_postgrse}},
            {zev_no_driver, driver, {driver_unavailable, zev_absent_driver}},
            {zev_no_driver, error, {adapter_failed, zev_no_driver}},
            {zev_no_driver, exit, {adapter_failed, zev_no_driver}},
            {zev_no_driver, reply, {adapter_failed, zev_no_driver}}]].

%% A module that loads but is not an adapter, and a value that is not a name.
not_an_adapter_test() ->
    ?assertEqual({error, {adapter_unavailable, lists}},
        zev_store:open(lists, settings(typo), library:models())),
    Result = zev_store:open(settings(typo), zev_sqlite, library:models()),
    ?assertEqual({error, invalid_adapter}, Result),
    ?assertNot(exposed(Result)).

%% The caller is linked to the connection. A failed open must not kill it.
caller_survives_test() ->
    {Pid, Ref} = spawn_monitor(fun() ->
        exit({returned, zev_store:open(zev_postgrse, settings(typo), library:models())})
    end),
    receive {'DOWN', Ref, process, Pid, Reason} ->
        ?assertEqual({returned, {error, {adapter_unavailable, zev_postgrse}}}, Reason)
    after 2000 -> error(timeout)
    end.

temporary_test() ->
    Connection = maps:get(connection, settings(typo)),
    {Result, Events} = capture(fun() ->
        try zev_store:temporary({zev_postgrse, Connection}, library:models(), fun(_) -> ran end)
        catch Class:Reason:Stack -> {Class, Reason, Stack}
        end
    end),
    ?assertMatch({error, {badmatch, {error, invalid_backend}}, _}, Result),
    ?assertNot(exposed(Result)),
    ?assertEqual([], [E || E <- Events, exposed(E)]).

pool(Adapter, Mode) ->
    Settings = settings(Mode),
    fun() -> #{models => library:models(), database => Settings, adapter => Adapter} end.

%% A misspelled adapter cannot heal. The pool refuses to start and names it.
pool_adapter_test() ->
    {Result, Events} = capture(fun() -> zev_pool:start_link(?MODULE, pool(zev_postgrse, typo)) end),
    ?assertEqual({error, {adapter_unavailable, zev_postgrse}}, Result),
    ?assertEqual([], [E || E <- Events, exposed(E)]).

init(typo) ->
    Options = (pool(zev_postgrse, typo))(),
    {ok, {#{}, [zev_pool:child_spec(?MODULE, Options)]}};
init(Setup) ->
    {ok, {#{}, [#{id => ?MODULE, start => {zev_pool, start_link, [?MODULE, Setup]}}]}}.

%% The supervisor's own report holds the child's start function. Only what
%% it prints matters here: the adapter's name and never the settings.
supervised_pool_test() ->
    process_flag(trap_exit, true),
    {Result, Events} = capture(fun() -> supervisor:start_link(?MODULE, pool(zev_postgrse, typo)) end),
    process_flag(trap_exit, false),
    ?assertMatch({error, {shutdown, {failed_to_start_child, ?MODULE,
                                     {adapter_unavailable, zev_postgrse}}}}, Result),
    ?assertNot(exposed(Result)),
    Reports = [E || #{msg := {report, #{label := {supervisor, start_error}}}} = E <- Events],
    ?assertMatch([_], Reports),
    ?assertNotEqual(nomatch, string:find(io_lib:format("~0tp", [Reports]), "zev_postgrse")),
    ?assertEqual([], [E || E <- Events, printed(E)]).

%% A driver is only found missing on connecting. The pool stays up, keeps
%% its ordinary retry schedule and reports the module on every call.
pool_driver_test_() ->
    [{atom_to_list(Mode), {timeout, 10, fun() ->
        {ok, Pool} = zev_pool:start_link(?MODULE, pool(zev_no_driver, Mode)),
        try
            {Results, Events} = capture(fun() ->
                timer:sleep(1000),
                [zev_pool:status(?MODULE), zev_pool:run(?MODULE, fun(_) -> error(ran) end),
                 zev_pool:run(?MODULE, #{wait => 50}, fun(_) -> error(ran) end)]
            end),
            ?assertEqual(lists:duplicate(3, {error, Expected}), Results),
            %% The first attempt and at least one reconnect.
            ?assert(attempts() >= 2),
            ?assertEqual(Logged, Events =/= []),
            ?assertEqual([], [E || E <- Events, exposed(E)])
        after
            gen_server:stop(Pool)
        end
      end}}
     || {Mode, Expected, Logged} <- [
            {driver, {driver_unavailable, zev_absent_driver}, false},
            {error, {adapter_failed, zev_no_driver}, false},
            %% A crash after connecting is logged, without the settings.
            {plan, unavailable, true}]].

%% OTP includes the child's start arguments in a raw start_error event.
%% Exercise the public child spec, including any variables its fun captures.
child_spec_adapter_test() ->
    Previous = process_flag(trap_exit, true),
    try
        {Result, Events} = capture(fun() -> supervisor:start_link(?MODULE, typo) end),
        ?assertMatch({error, {shutdown, {failed_to_start_child, ?MODULE,
                                         {adapter_unavailable, zev_postgrse}}}}, Result),
        ?assertNot(exposed(Result)),
        ?assert(lists:any(fun(#{msg := {report, #{label := {supervisor, start_error}}}}) -> true;
                             (_) -> false end, Events)),
        ?assertNot(lists:any(fun exposed/1, Events))
    after process_flag(trap_exit, Previous) end.

%% A supervisor may log the child's start arguments even on success.
%% A named setup function keeps the credentials out of those arguments.
driver_options() ->
    (pool(zev_no_driver, driver))().

supervised_driver_test() ->
    {Result, Events} = capture(fun() ->
        {ok, Sup} = supervisor:start_link(?MODULE, fun ?MODULE:driver_options/0),
        try
            timer:sleep(500),
            zev_pool:status(?MODULE)
        after gen_server:stop(Sup) end
    end),
    ?assertEqual({error, {driver_unavailable, zev_absent_driver}}, Result),
    ?assertNot(lists:any(fun exposed/1, Events)).

direct_owner_lifetime_test() ->
    Parent = self(),
    {Owner, Ref} = spawn_monitor(fun() ->
        {ok, Db} = zev_store:open(~":memory:", library:models()),
        Parent ! {self(), Db}
    end),
    Store = receive {Owner, Handle} -> Handle after 1000 -> error(open_timeout) end,
    receive {'DOWN', Ref, process, Owner, normal} -> ok after 1000 -> error(owner_timeout) end,
    {Connection, _, _} = Store,
    Monitor = monitor(process, Connection),
    receive {'DOWN', Monitor, process, Connection, _} -> ok after 1000 -> error(connection_survived) end,
    ?assertEqual({error, unavailable}, zev_store:plan(Store)).
