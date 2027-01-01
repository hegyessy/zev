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
-define(ORIGIN, ~"https://ORIGIN-MARKER.example").

assets_test() ->
    #{~"zev-socket.js" := Module} = zev_websocket:assets(),
    ?assertMatch({_, _}, binary:match(Module, ~"export function connect(")),
    {ok, Types} = file:read_file(filename:join(code:priv_dir(zev_websocket), "zev-socket.d.ts")),
    ?assertMatch({_, _}, binary:match(Types, ~"export function connect(")).

options_test() ->
    Valid = #{handler => ?MODULE, origins => [~"https://board.example"]},
    ?assertEqual(Valid, zev_websocket:options(Valid)),
    ?assertEqual(#{handler => ?MODULE}, zev_websocket:options(#{handler => ?MODULE})),
    lists:foreach(fun({Key, Reason, Options}) ->
        ?assertError({invalid_option, websocket, Key, Reason}, zev_websocket:options(Options))
    end, invalid_options()).

%% Each mistake, with the option and reason it must be reported under.
invalid_options() ->
    Valid = #{handler => ?MODULE},
    [{close_codes, expected_legacy_or_actions, Valid#{close_codes => ?TOKEN}},
     {handler, required, #{}},
     {handler, required, #{origins => []}},
     %% A loaded module with none of the callbacks, one with all but
     %% authenticate/1, one that does not exist, and a name that is not a module.
     {handler, expected_channel_module, #{handler => lists}},
     {handler, expected_channel_module, #{handler => zev_websocket_channel_only}},
     {handler, expected_channel_module, #{handler => zev_websocket_no_such_module}},
     {handler, expected_channel_module, #{handler => ~"zev_websocket_tests"}},
     %% A binary, character lists, and an improper list.
     {origins, expected_binary_list, Valid#{origins => ?ORIGIN}},
     {origins, expected_binary_list, Valid#{origins => [binary_to_list(?ORIGIN)]}},
     {origins, expected_binary_list, Valid#{origins => [?ORIGIN | ?ORIGIN]}},
     {options, {unknown_keys, [orgins, timeout]}, Valid#{timeout => 60000, orgins => []}},
     {options, expected_map, [{handler, ?MODULE}]}].

%% A route mounted without options/1 is checked on each upgrade. The exception
%% names the option and carries neither the request nor the supplied value.
invalid_options_keep_the_request_private_test() ->
    Req = #{headers => request_headers(), pid => self(), streamid => 1},
    lists:foreach(fun({Key, Reason, Options}) ->
        try zev_websocket:init(Req, Options) of
            Result -> error({accepted, Key, element(1, Result)})
        catch Class:Raised:Stack ->
            ?assertEqual({error, {invalid_option, websocket, Key, Reason}}, {Class, Raised}),
            assert_private({Raised, Stack})
        end
    end, invalid_options()).

%% The same through a real listener, where Cowboy and OTP write the crash reports.
listener_test() ->
    {ok, Started} = application:ensure_all_started(cowboy),
    Dispatch = cowboy_router:compile([{'_', [
        {"/v1", zev_websocket, zev_websocket:options(#{handler => ?MODULE})},
        {"/unchecked", zev_websocket, #{}}
    ]}]),
    {ok, _} = cowboy:start_clear(?MODULE, [{ip, {127, 0, 0, 1}}, {port, 0}],
        #{env => #{dispatch => Dispatch}}),
    try
        Port = ranch:get_port(?MODULE),
        ?assertMatch(<<"HTTP/1.1 101 ", _/binary>>, upgrade(Port, ~"/v1")),
        {Response, Events} = logged(all, fun() ->
            Status = upgrade(Port, ~"/unchecked"),
            {Status, cowboy_report()}
        end),
        ?assertMatch({<<"HTTP/1.1 500 ", _/binary>>, _}, Response),
        {_, Report} = Response,
        %% OTP's crash report for the request process precedes Cowboy's.
        ?assertMatch([_ | _], [E || #{msg := {report, #{label := {proc_lib, crash}}}} = E <- Events]),
        Logged = unicode:characters_to_binary(io_lib:format("~0tp", [[Report | Events]])),
        ?assertNotEqual(nomatch, binary:match(Logged, ~"{invalid_option,websocket,handler,required}")),
        assert_private([Report | Events])
    after
        ok = cowboy:stop_listener(?MODULE),
        lists:foreach(fun application:stop/1, lists:reverse(Started))
    end.

upgrade(Port, Path) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    ok = gen_tcp:send(Socket, [~"GET ", Path, ~" HTTP/1.1\r\nHost: localhost\r\n",
        ~"Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n",
        ~"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n",
        [[Name, ~": ", Value, ~"\r\n"] || Name := Value <- request_headers()], ~"\r\n"]),
    {ok, Status} = gen_tcp:recv(Socket, 13, 5000),
    ok = gen_tcp:close(Socket),
    Status.

%% Cowboy logs the crash after it answers, from the connection process.
cowboy_report() ->
    receive
        {log, #{msg := {report, #{label := {error_logger, error_msg}}}} = Event} -> Event
    after 2000 -> error(no_cowboy_report)
    end.

request_headers() ->
    #{~"cookie" => ?COOKIE, ~"authorization" => <<"Bearer ", (?TOKEN)/binary>>}.

assert_private(Term) ->
    Text = unicode:characters_to_binary(io_lib:format("~0tp", [Term])),
    ?assertEqual(nomatch, binary:match(Text,
        [?TOKEN, ?IDENTITY, ~"COOKIE-MARKER", ~"ORIGIN-MARKER"])).

session_origin_test() ->
    Allowed = ~"https://board.example",
    Opts = {session, ?IDENTITY, #{handler => ?MODULE, origins => [Allowed]}},
    Req = #{headers => #{~"origin" => Allowed}, pid => self(), streamid => 1},
    ?assertMatch({cowboy_websocket, _, _, _}, zev_websocket:init(Req, Opts)),
    lists:foreach(fun(Headers) ->
        ?assertMatch({ok, _, none}, zev_websocket:init(Req#{headers := Headers}, Opts))
    end, [#{}, #{~"origin" => ~"null"}, #{~"origin" => ~"https://other.example"},
          #{~"origin" => Allowed, ~"authorization" => ?TOKEN}]).

origin_test() ->
    Allowed = ~"https://board.example",
    Opts = #{handler => ?MODULE, origins => [Allowed]},
    Req = #{headers => #{~"origin" => Allowed}, pid => self(), streamid => 1},
    ?assertMatch({cowboy_websocket, _, _, _}, zev_websocket:init(Req, Opts)),
    ?assertMatch({ok, _, _}, zev_websocket:init(Req, #{handler => ?MODULE})),
    Other = Req#{headers => #{~"origin" => ~"https://board.example.evil"}},
    ?assertMatch({ok, _, _}, zev_websocket:init(Other, Opts)).

session_join_test() ->
    Origin = ~"https://board.example",
    Opts = {session, {self(), ?IDENTITY}, #{handler => ?MODULE, origins => [Origin]}},
    {cowboy_websocket, _, S, _} = zev_websocket:init(#{headers => #{~"origin" => Origin}}, Opts),
    ok = init_socket(S),
    Join = #{id => 1, op => join, topic => room},
    {#{~"error" := ~"invalid"}, S1} = text(send(Join#{token => invalid}, S)),
    receive checked -> error(mixed_credential_checked) after 0 -> ok end,
    {[], Pending} = send(Join, S1),
    receive {member, _} -> ok after 1000 -> error(no_member) end,
    {#{~"ok" := true}, Joined} = next(Pending),
    ok = zev_websocket:terminate(stop, #{}, Joined).

action_codes_test() ->
    {cowboy_websocket, _, S, _} = zev_websocket:init(#{headers => #{}},
        #{handler => ?MODULE, close_codes => actions}),
    ok = init_socket(S),
    ?assertMatch({[{close, 4400, <<>>}], _}, send(#{id => 0}, S)),
    ?assertMatch({[{close, 4400, <<>>}], _}, send(#{id => 1, slot => <<>>}, S)),
    ?assertMatch({[{close, 4408, <<>>}], _}, zev_websocket:websocket_info(authenticate, S)),
    {[], P} = send(#{id => 1, op => join, topic => private, token => alice}, S),
    ?assertMatch({[{close, 4401, <<>>}], _}, event(P)),
    ok = zev_websocket:terminate(stop, #{}, P),
    Bad = #{id => 1, op => join, topic => room, token => wrong},
    Denied = lists:foldl(fun(_, Acc) ->
        {#{~"error" := ~"forbidden"}, Next} = text(send(Bad, Acc)), Next
    end, S, [1,2,3]),
    ?assertMatch({[{close, 4429, <<>>}], _}, send(Bad, Denied)).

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

join_budget_test() ->
    Join = #{id => 1, op => join, topic => room, token => invalid},
    S = lists:foldl(fun(Token, Acc) ->
        {#{~"error" := ~"forbidden"}, Next} = text(send(Join#{token => Token}, Acc)),
        receive checked -> ok after 1000 -> error(no_check) end,
        Next
    end, socket(), [invalid, throws, invalid]),
    ?assertMatch({[{close, 1008, _}], _}, send(Join, S)),
    receive checked -> error(extra_check) after 0 -> ok end.

join_budget_denied_membership_test() ->
    Join = #{id => 1, op => join, topic => denied, token => alice},
    S = lists:foldl(fun(_, Acc) ->
        {[], Pending} = send(Join, Acc),
        {#{~"error" := ~"forbidden"}, Next} = next(Pending),
        Next
    end, socket(), lists:seq(1, 3)),
    ?assertMatch({[{close, 1008, _}], _}, send(Join, S)).

join_budget_capacity_is_not_forbidden_test() ->
    Join = #{id => 1, op => join, topic => busy, token => alice},
    S = lists:foldl(fun(_, Acc) ->
        {[], Pending} = send(Join, Acc),
        {#{~"error" := ~"unavailable"}, Next} = next(Pending),
        Next
    end, socket(), lists:seq(1, 3)),
    {_, Joined} = join(~"a", S),
    ok = zev_websocket:terminate(stop, #{}, Joined).

join_budget_across_leaves_test() ->
    S = lists:foldl(fun(_, Acc) ->
        {_, Joined} = join(~"a", Acc),
        {#{~"ok" := true}, Next} = text(send(#{slot => a, id => 2, op => leave}, Joined)),
        Next
    end, socket(), lists:seq(1, 16)),
    ?assertMatch({[{close, 1008, _}], _},
        send(#{id => 1, op => join, topic => room, token => alice}, S)).

command_budget_test() ->
    {_, S1} = join(~"a", socket()),
    {_, S2} = join(~"b", S1),
    {_, S3} = join(~"c", S2),
    Full = lists:foldl(fun({Slot, Id}, Acc) ->
        {[], Next} = send(#{id => Id, op => block, slot => Slot}, Acc),
        Next
    end, S3, [{Slot, Id} || Slot <- [a, b], Id <- lists:seq(1, 8)]),
    Echo = #{id => 1, op => echo, slot => c},
    ?assertMatch({#{~"error" := ~"unavailable"}, _}, text(send(Echo, Full))),
    ?assertMatch({#{~"error" := ~"unavailable"}, _},
        text(send(#{id => 1, op => join, topic => room, token => alice}, Full))),
    {#{~"ok" := true}, Room} = text(send(#{id => 9, op => leave, slot => a}, Full)),
    {[], Sent} = send(Echo, Room),
    {#{~"echo" := true}, Done} = next(Sent),
    ok = zev_websocket:terminate(stop, #{}, Done).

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
    Pid = receive {websocket_join_blocked, P} -> P after 1000 -> error(no_join) end,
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
    end, S, lists:seq(1, 8)),
    ?assertMatch({[{close, 1008, _}], _}, send(#{id => 8, op => echo, slot => a}, Pending)),
    ?assertMatch({#{~"error" := ~"unavailable"}, _}, text(send(#{id => 9, op => echo, slot => a}, Pending))),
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
    end, S3, [huge, unencodable, duplicate, nested_duplicate]),
    ok = zev_websocket:terminate(stop, #{}, Final).

authenticate_failure_is_logged_test() ->
    Join = #{id => 1, op => join, topic => board, token => ?TOKEN},
    S = socket(#{~"cookie" => ?COOKIE}),
    {Refused, []} = logged(fun() -> send(Join#{token => wrong}, S) end),
    {Failed, Events} = logged(fun() -> outage(fun() -> send(Join, S) end) end),
    %% Compare the wire frames. The socket state includes the time of each
    %% attempt, and the two attempts can fall in different milliseconds.
    ?assertMatch({#{~"id" := 1, ~"ok" := false, ~"error" := ~"forbidden"}, _}, text(Failed)),
    ?assertEqual(element(1, Refused), element(1, Failed)),
    assert_callback_report(authenticate, 1, Events).

channel_join_exception_test() ->
    Join = #{id => 1, op => join, topic => outage, token => ?TOKEN},
    S = socket(#{~"cookie" => ?COOKIE}),
    {Result, Events} = logged(all, fun() ->
        {[], Joining} = send(Join, S),
        next(Joining)
    end),
    ?assertMatch({#{~"id" := 1, ~"ok" := false, ~"error" := ~"unavailable"}, _}, Result),
    Reports = [Event || #{msg := {report, #{event := zev_channels_callback_failed,
        callback := {?MODULE, authorize, 3}}}} = Event <- Events],
    assert_private(Events),
    assert_callback_report(zev_channels_callback_failed, authorize, 3, Reports).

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
    assert_callback_report(zev_websocket_callback_failed, Function, Arity, Events).

assert_callback_report(Kind, Function, Arity, Events) ->
    ?assertMatch([_], Events),
    [#{level := error, msg := {report, Report}, meta := #{report_cb := Format}} = Event] = Events,
    ?assertEqual(#{event => Kind,
        callback => {?MODULE, Function, Arity}, class => error}, Report),
    {Text, Args} = Format(Report),
    Line = unicode:characters_to_binary(io_lib:format(Text, Args)),
    Name = iolist_to_binary(io_lib:format("~ts:~ts/~B", [?MODULE, Function, Arity])),
    ?assertNotEqual(nomatch, binary:match(Line, Name)),
    assert_private({Event, Line}),
    Logged = unicode:characters_to_binary(io_lib:format("~0tp ~ts", [Event, Line])),
    ?assertEqual(nomatch, binary:match(Logged, ~"identity_service_down")).

%% Run Fun while the identity service is down for this socket process.
outage(Fun) ->
    put(outage, true),
    try Fun() after erase(outage) end.

%% Collect the log events this process emits while Fun runs, or with `all`
%% those of every process. The expected errors stay off the console.
logged(Fun) -> logged(self(), Fun).

logged(From, Fun) ->
    Console = case logger:get_handler_config(default) of
        {ok, #{level := Level}} -> Level;
        _ -> none
    end,
    _ = logger:set_handler_config(default, level, none),
    ok = logger:add_handler(?MODULE, ?MODULE, #{level => all, config => {self(), From}}),
    try Fun() of
        Result -> {Result, logged()}
    after
        ok = logger:remove_handler(?MODULE),
        _ = logger:set_handler_config(default, level, Console)
    end.

logged() -> receive {log, Event} -> [Event | logged()] after 0 -> [] end.

%% Logger handlers run in the process that logs.
log(#{meta := #{pid := Pid}} = Event, #{config := {Owner, From}})
        when From =:= all; From =:= Pid ->
    Owner ! {log, Event},
    ok;
log(_, _) -> ok.

socket() -> socket(#{}).

socket(Headers) ->
    {cowboy_websocket, _, S, #{max_frame_size := 4096, idle_timeout := 60000}} =
        zev_websocket:init(#{headers => Headers}, #{handler => ?MODULE}),
    ok = init_socket(S),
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
authenticate(~"invalid") -> self() ! checked, {error, forbidden};
authenticate(~"throws") -> self() ! checked, error(unavailable);
authenticate(Token) -> {ok, {self(), Token}}.

authorize(Identity, ~"outage", join) -> error({identity_service_down, Identity});
authorize(_, ~"denied", join) -> false;
authorize({Owner, _}, ~"private", view) -> Owner =/= self();
authorize(Identity, Topic, view) ->
    get(outage) =/= true orelse error({identity_service_down, Identity, Topic}),
    true;
authorize(_, _, _) -> true.

init(_, ~"busy", _) -> {error, unavailable};
init({Owner, _}, ~"slow", _) ->
    Owner ! {websocket_join_blocked, self()},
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
handle_request(#{~"op" := ~"duplicate"}, State) -> {ok, #{echo => 1, ~"echo" => 2}, State};
handle_request(#{~"op" := ~"nested_duplicate"}, State) ->
    {ok, #{items => [#{echo => 1, ~"echo" => 2}]}, State};
handle_request(#{~"op" := ~"huge"}, State) -> {ok, #{body => binary:copy(~"a", 65536)}, State}.

request_deadline_test_() ->
    {timeout, 12, fun() ->
        {A, S0} = join(~"a", socket()),
        Watch = monitor(process, A),
        {_, S1} = join(~"b", S0),
        {[], Waiting} = send(#{id => 2, slot => a, op => block}, S1),
        Wrong = {timeout, make_ref(), {request, ~"a", 2}},
        ?assertEqual({[], Waiting}, zev_websocket:websocket_info(Wrong, Waiting)),
        Timeout = receive {timeout, _, {request, ~"a", 2}} = Msg -> Msg
            after 8000 -> error(no_request_timer) end,
        {#{~"slot" := ~"a", ~"ended" := true}, S2} =
            text(zev_websocket:websocket_info(Timeout, Waiting)),
        receive {'DOWN', Watch, process, A, killed} -> ok after 1000 -> error(leaked_worker) end,
        {_, S3} = join(~"a", S2),
        {[], S4} = send(#{id => 2, slot => a, op => echo}, S3),
        ?assertEqual({[], S4}, zev_websocket:websocket_info(Timeout, S4)),
        {#{~"echo" := true}, S5} = next(S4),
        {[], S6} = send(#{id => 2, slot => b, op => echo}, S5),
        {#{~"slot" := ~"b", ~"echo" := true}, S7} = next(S6),
        ok = zev_websocket:terminate(stop, #{}, S7)
    end}.

worker_exit_test() ->
    {A, S0} = join(~"a", socket()),
    {_, S1} = join(~"b", S0),
    exit(A, kill),
    Down = receive {'DOWN', _, process, A, killed} = Msg -> Msg
        after 1000 -> error(no_worker_monitor) end,
    {#{~"slot" := ~"a", ~"ended" := true}, S2} = text(zev_websocket:websocket_info(Down, S1)),
    {[], S3} = send(#{id => 2, slot => b, op => echo}, S2),
    {#{~"echo" := true}, S4} = next(S3),
    ok = zev_websocket:terminate(stop, #{}, S4).

blocked_join_timeout_test_() ->
    {timeout, 10, fun() ->
        ?assertEqual({error, timeout}, zev_channels:join(?MODULE, {self(), alice}, ~"slow", #{})),
        Pid = receive {websocket_join_blocked, P} -> P after 1000 -> error(no_join) end,
        Ref = monitor(process, Pid),
        receive
            {'DOWN', Ref, process, Pid, Reason} when Reason =:= killed; Reason =:= noproc -> ok
        after 1000 -> error(leaked_join)
        end
    end}.

%% EUnit can reuse the caller for other modules, including trace tests.
%% Real Cowboy sockets own their process. Contain the flag in this fixture.
init_socket(S) ->
    Before = process_flag(sensitive, false),
    try
        {[], S} = zev_websocket:websocket_init(S),
        ?assertEqual(true, process_flag(sensitive, false))
    after process_flag(sensitive, Before) end.

private_socket_test() ->
    Before = process_flag(sensitive, false),
    try
        _ = socket(),
        ?assertEqual(false, process_flag(sensitive, true)),
        _ = socket(),
        ?assertEqual(true, process_flag(sensitive, false))
    after process_flag(sensitive, Before) end.

active_slot_revocation_test() ->
    {Worker, S} = join(~"active", socket()),
    Ref = monitor(process, Worker),
    try
        ?assertEqual({[ping], S}, zev_websocket:websocket_info(heartbeat, S)),
        ?assertMatch({[{close, 1008, _}], S},
            zev_websocket:websocket_info({zev_channel, Worker, revoked}, S))
    after zev_websocket:terminate(normal, #{}, S) end,
    receive {'DOWN', Ref, process, Worker, _} -> ok
    after 1000 -> error(worker_survived_termination) end.

credit_timeout_test_() -> {timeout, 22, fun() ->
    {Worker, Joined} = join(~"active", socket()),
    Worker ! change,
    {#{~"seq" := _}, Waiting} = next(Joined),
    try
        Old = {timeout, make_ref(), {credit, ~"active"}},
        ?assertEqual({[], Waiting}, zev_websocket:websocket_info(Old, Waiting)),
        receive {timeout, _, {credit, ~"active"}} = Timer ->
            ?assertMatch({[{close, 1008, _}], Waiting}, zev_websocket:websocket_info(Timer, Waiting))
        after 18000 -> error(no_credit_deadline) end
    after zev_websocket:terminate(normal, #{}, Waiting) end
end}.
