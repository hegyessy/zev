-module(zev_websocket_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").
-behaviour(zev_websocket).
-behaviour(zev_channels).
-export([authenticate/1, authorize/3, init/3, view/1, handle_request/2]).
-export([log/2]).

%% Values a log event must never repeat.
-define(TOKEN, ~"TOKEN-MARKER").
-define(IDENTITY, ~"IDENTITY-MARKER").
-define(COOKIE, ~"session=COOKIE-MARKER").

origin_test() ->
    Allowed = ~"https://board.example",
    Opts = #{handler => ?MODULE, origins => [Allowed]},
    Req = #{headers => #{~"origin" => Allowed}, pid => self(), streamid => 1},
    ?assertMatch({cowboy_websocket, _, _, _}, zev_websocket:init(Req, Opts)),
    ?assertMatch({ok, _, _}, zev_websocket:init(Req, #{handler => ?MODULE})),
    Other = Req#{headers => #{~"origin" => ~"https://board.example.evil"}},
    ?assertMatch({ok, _, _}, zev_websocket:init(Other, Opts)).

reject_bad_frames_test() ->
    S = socket(),
    lists:foreach(fun(Frame) ->
        ?assertMatch({[{close, 1008, _}], _}, send(Frame, S))
    end, [[], #{id => 0}, #{id => 1.0}, #{id => 9007199254740992}, #{seen => 1, id => 2},
          #{id => 1, slot => <<>>}, #{id => 1, slot => null}, #{id => 1, slot => binary:copy(~"x", 33)}]),
    lists:foreach(fun(Data) ->
        ?assertMatch({[{close, 1007, _}], _}, zev_websocket:websocket_handle({text, Data}, S))
    end, [~"{", ~B'{"id":2,"id":3}', ~"{}{}"]),
    ?assertMatch({[{close, 1003, _}], _}, zev_websocket:websocket_handle({binary, <<>>}, S)).

rate_limit_test() ->
    %% Allow one second boundary during the burst.
    Count = burst(1, socket()),
    ?assert(Count >= 257 andalso Count =< 513).

burst(N, S) when N =< 513 ->
    case send(#{seen => N}, S) of
        {[], Next} -> burst(N + 1, Next);
        {[{close, 1008, _}], _} -> N
    end.

identity_test() ->
    Join = #{id => 1, op => join, topic => board, token => alice},
    {[], S} = send(Join#{topic => denied}, socket()),
    {#{~"error" := ~"forbidden"}, S1} = next(S),
    {[], S2} = send(Join#{token => bob, number => 3}, S1),
    {#{~"error" := ~"forbidden"}, Pending} = text(send(Join#{slot => b}, S2)),
    {#{~"state" := Params}, S3} = next(Pending),
    ?assertEqual(#{~"number" => 3}, Params),
    {#{~"ok" := true}, S4} = text(send(#{id => 2, op => leave}, S3)),
    ?assertMatch({#{~"error" := ~"forbidden"}, _}, text(send(Join, S4))).

slot_limit_test() ->
    S = lists:foldl(fun(N, Acc) ->
        {_, Next} = join(integer_to_binary(N), Acc),
        Next
    end, socket(), lists:seq(1, 8)),
    Full = send(#{id => 1, op => join, topic => board, token => alice}, S),
    ?assertMatch({#{~"error" := ~"unavailable"}, _}, text(Full)),
    ok = zev_websocket:terminate(stop, #{}, S).

blocked_join_test() ->
    {[], Pending} = send(#{id => 1, slot => a, op => join, topic => slow, token => alice}, socket()),
    Pid = receive {blocked, P} -> P after 1000 -> error(no_join) end,
    Monitor = monitor(process, Pid),
    {_, S} = join(~"b", Pending),
    ok = zev_websocket:terminate(stop, #{}, S),
    receive {'DOWN', Monitor, process, Pid, killed} -> ok after 1000 -> error(leaked_join) end.

blocked_slot_test() ->
    {A, S} = join(~"a", socket()),
    Monitor = monitor(process, A),
    Pending = lists:foldl(fun(Id, Acc) ->
        {[], Next} = send(#{id => Id, op => block, slot => a}, Acc),
        Next
    end, S, lists:seq(1, 128)),
    ?assertMatch({[{close, 1008, _}], _}, send(#{id => 128, op => echo, slot => a}, Pending)),
    ?assertMatch({#{~"error" := ~"unavailable"}, _}, text(send(#{id => 129, op => echo, slot => a}, Pending))),
    {_, S2} = join(~"b", Pending),
    {[], S3} = send(#{id => 2, op => echo, slot => b}, S2),
    {#{~"slot" := ~"b", ~"id" := 2, ~"echo" := true}, S4} = next(S3),
    {#{~"ok" := true}, S5} = text(send(#{id => 130, op => leave, slot => a}, S4)),
    receive {'DOWN', Monitor, process, A, killed} -> ok after 1000 -> error(leaked_worker) end,
    ok = zev_websocket:terminate(stop, #{}, S5).

generation_test() ->
    {A, S} = join(~"a", socket()),
    A ! change,
    {#{~"seq" := Old}, S1} = next(S),
    {_, S2} = text(send(#{id => 2, slot => a, op => leave}, S1)),
    {B, S3} = join(~"a", S2),
    B ! change,
    {#{~"seq" := New}, S4} = next(S3),
    ?assert(New > Old),
    B ! change,
    {[], Hold} = send(#{slot => a, seen => Old}, S4),
    {[], StillHeld} = send(#{slot => b, seen => New}, Hold),
    ?assertEqual({[], StillHeld}, zev_websocket:websocket_info({zev_channel, A, revoked}, StillHeld)),
    {[], S5} = send(#{id => 2, slot => a, op => echo}, StillHeld),
    Late = {zev_channel, A, {reply, 2, {ok, #{old => true}}}},
    ?assertEqual({[], S5}, zev_websocket:websocket_info(Late, S5)),
    {#{~"echo" := true}, S6} = next(S5),
    {[], S7} = send(#{slot => a, seen => New}, S6),
    {#{~"seq" := Latest}, S8} = next(S7),
    ?assert(Latest > New),
    ok = zev_websocket:terminate(stop, #{}, S8).

recheck_before_sending_test() ->
    {[], S} = send(#{id => 1, op => join, topic => private, token => alice}, socket()),
    ?assertMatch({[{close, 1008, _}], _}, event(S)),
    ok = zev_websocket:terminate(stop, #{}, S).

metrics_test() ->
    ok = zev_metrics:attach(),
    try
        {[], Joining} = send(#{id => 1, op => join, topic => board, token => alice}, socket()),
        {[{text, Data}], S} = event(Joining),
        %% The oversized reply ends the slot without handing its body to Cowboy.
        {[], Pending} = send(#{id => 2, op => huge}, S),
        {[{close, 1011, _}], Closing} = event(Pending),
        ok = zev_websocket:terminate(stop, #{}, Closing),
        #{websocket_bytes := Bytes, websocket_disconnects := 1} = zev_metrics:snapshot(),
        ?assertEqual(iolist_size(Data), Bytes)
    after zev_metrics:detach() end.

authentication_timeout_test() ->
    ?assertMatch({[{close, 1008, _}], _}, zev_websocket:websocket_info(authenticate, socket())),
    {_, Joined} = join(~"a", socket()),
    ?assertEqual({[], Joined}, zev_websocket:websocket_info(authenticate, Joined)),
    ok = zev_websocket:terminate(stop, #{}, Joined).

invalid_output_test() ->
    {_, S} = join(~"a", socket()),
    {[], S1} = send(#{id => 2, slot => a, op => spoof}, S),
    {#{~"slot" := ~"a", ~"ended" := true}, S2} = next(S1),
    {_, S3} = join(~"b", S2),
    Final = lists:foldl(fun(Op, Acc) ->
        {_, Joined} = join(~"a", Acc),
        {[], Pending} = send(#{id => 2, slot => a, op => Op}, Joined),
        {#{~"slot" := ~"a", ~"ended" := true}, Next} = next(Pending),
        {[], Echo} = send(#{id => 3, slot => b, op => echo}, Next),
        {#{~"slot" := ~"b", ~"echo" := true}, Active} = next(Echo),
        Active
    end, S3, [huge, unencodable]),
    ok = zev_websocket:terminate(stop, #{}, Final).

authenticate_failure_is_logged_test() ->
    Join = #{id => 1, op => join, topic => board, token => ?TOKEN},
    S = socket(#{~"cookie" => ?COOKIE}),
    {Refused, []} = logged(fun() -> send(Join#{token => wrong}, S) end),
    {Failed, Events} = logged(fun() -> outage(fun() -> send(Join, S) end) end),
    %% The client cannot tell a failed lookup from a wrong credential.
    ?assertMatch({#{~"id" := 1, ~"ok" := false, ~"error" := ~"forbidden"}, _}, text(Failed)),
    ?assertEqual(Refused, Failed),
    assert_callback_report(authenticate, 1, Events).

authorize_failure_is_logged_test() ->
    Join = #{id => 1, op => join, topic => board, token => ?TOKEN},
    {[], Joining} = send(Join, socket(#{~"cookie" => ?COOKIE})),
    %% The channel accepted the join; the adapter's check before delivery raises.
    {Delivery, Events} = logged(fun() -> outage(fun() -> event(Joining) end) end),
    ?assertMatch({[{close, 1008, <<>>}], _}, Delivery),
    assert_callback_report(authorize, 3, Events),
    ok = zev_websocket:terminate(stop, #{}, Joining),
    {[], Pending} = send(Join, socket(#{~"cookie" => ?COOKIE})),
    {#{~"ok" := true}, Joined} = next(Pending),
    {Heartbeat, Later} = logged(fun() ->
        outage(fun() -> zev_websocket:websocket_info(heartbeat, Joined) end)
    end),
    ?assertMatch({[{close, 1008, <<>>}], _}, Heartbeat),
    assert_callback_report(authorize, 3, Later),
    ok = zev_websocket:terminate(stop, #{}, Joined).

%% Exactly one event, naming the callback and carrying nothing from the request.
assert_callback_report(Function, Arity, Events) ->
    ?assertMatch([_], Events),
    [#{level := error, msg := {report, Report}, meta := #{report_cb := Format}} = Event] = Events,
    ?assertEqual(#{event => zev_websocket_callback_failed,
        callback => {?MODULE, Function, Arity}, class => error}, Report),
    {Text, Args} = Format(Report),
    Line = unicode:characters_to_binary(io_lib:format(Text, Args)),
    Name = iolist_to_binary(io_lib:format("~ts:~ts/~B", [?MODULE, Function, Arity])),
    ?assertNotEqual(nomatch, binary:match(Line, Name)),
    Logged = unicode:characters_to_binary(io_lib:format("~0tp ~ts", [Event, Line])),
    ?assertEqual(nomatch, binary:match(Logged,
        [?TOKEN, ?IDENTITY, ~"COOKIE-MARKER", ~"identity_service_down"])).

%% Run Fun while the identity service is down for this socket process.
outage(Fun) ->
    put(outage, true),
    try Fun() after erase(outage) end.

%% Collect the log events this process emits while Fun runs.
logged(Fun) ->
    ok = logger:add_handler(?MODULE, ?MODULE, #{level => all, config => self()}),
    try Fun() of
        Result -> {Result, logged()}
    after
        ok = logger:remove_handler(?MODULE)
    end.

logged() -> receive {log, Event} -> [Event | logged()] after 0 -> [] end.

%% Logger handlers run in the process that logs.
log(#{meta := #{pid := Owner}} = Event, #{config := Owner}) -> Owner ! {log, Event}, ok;
log(_, _) -> ok.

socket() -> socket(#{}).

socket(Headers) ->
    {cowboy_websocket, _, S, #{max_frame_size := 4096, idle_timeout := 60000}} =
        zev_websocket:init(#{headers => Headers}, #{handler => ?MODULE}),
    {[], S} = zev_websocket:websocket_init(S),
    S.

join(Slot, S) ->
    {[], S1} = send(#{id => 1, op => join, topic => room, token => alice, slot => Slot}, S),
    Pid = receive {member, P} -> P after 1000 -> error(no_member) end,
    {#{~"id" := 1, ~"slot" := Slot, ~"ok" := true}, Next} = next(S1),
    {Pid, Next}.

send(Map, S) -> zev_websocket:websocket_handle({text, iolist_to_binary(json:encode(Map))}, S).

event(S) ->
    receive
        {zev_channel, _, _} = Msg -> zev_websocket:websocket_info(Msg, S)
    after 1000 -> error(no_event)
    end.

next(S) -> text(event(S)).
text({[{text, Data}], S}) -> {json:decode(iolist_to_binary(Data)), S}.

%% The outage flag is set only in a socket process, so channel workers never see it.
authenticate(~"wrong") -> {error, forbidden};
authenticate(?TOKEN = Token) ->
    get(outage) =/= true orelse error({identity_service_down, Token}),
    {ok, {self(), ?IDENTITY}};
authenticate(Token) -> {ok, {self(), Token}}.

authorize(_, ~"denied", join) -> false;
authorize({Owner, _}, ~"private", view) -> Owner =/= self();
authorize(Identity, Topic, view) ->
    get(outage) =/= true orelse error({identity_service_down, Identity, Topic}),
    true;
authorize(_, _, _) -> true.

init({Owner, _}, ~"slow", _) ->
    Owner ! {blocked, self()},
    receive resume -> {ok, #{}, #{}} end;
init({Owner, _}, ~"room", Params) ->
    Owner ! {member, self()},
    {ok, Params, #{signal => change}};
init(_, _, Params) -> {ok, Params, #{}}.

view(Params) -> {Params, Params}.

handle_request(#{~"op" := ~"block"}, State) -> receive resume -> {ok, #{}, State} end;
handle_request(#{~"op" := ~"echo"}, State) -> {ok, #{echo => true}, State};
handle_request(#{~"op" := ~"spoof"}, State) -> {ok, #{~"slot" => ~"b"}, State};
handle_request(#{~"op" := ~"unencodable"}, State) -> {ok, #{bad => {tuple}}, State};
handle_request(#{~"op" := ~"huge"}, State) -> {ok, #{body => binary:copy(~"a", 65536)}, State}.
