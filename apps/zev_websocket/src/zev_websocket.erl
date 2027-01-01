-module(zev_websocket).
-moduledoc """
Serve `zev_channels` over a Cowboy WebSocket. Mount the v1 protocol explicitly
in your listener's route table, for example in `src/board_app.erl`.

```erlang
Dispatch = cowboy_router:compile([{'_', [
    {"/v1", zev_websocket, zev_websocket:options(#{handler => board_channel})}
]}]).
```

Implement both `zev_channels` and `zev_websocket` in `board_channel`.
By default, only clients without an Origin header can connect. Add
`origins => [~"https://board.example"]` to accept exact matches as well.
`options/1` checks the route's options once, so a mistake stops the
application at startup and names the option. A route mounted without it is
checked on every upgrade instead: a mistake answers 500 and Cowboy logs the
same `{invalid_option, websocket, Key, Reason}` error, without the request.
Use TLS for real credentials and configure a finite transport send timeout.
The socket process authenticates each join and rechecks view access before
delivery and on each heartbeat. Keep these checks quick so other memberships
on the same connection can make progress.

For a route with an authenticated server session, pass
`{session, Principal, Options}` as the trusted Cowboy handler options.
The route must derive Principal from the session. Require an exact Origin
in the options and omit the token on every join. This mode rejects an
Authorization header and bypasses `authenticate/1`. Include a revocation
guard in Principal and check it in `authorize/3` and at the point of
mutation. The session guard does not extend idle expiry. Expiry or a
session write in another tab invalidates the guard. Check the session
over HTTP and sign in if needed before reconnecting. Validate the inner
options map with `options/1` before wrapping it. Standalone token routes
keep the original contract.

If `authenticate/1` raises, the join returns `forbidden`. If the channel
worker's `authorize/3` raises during the join, it reports
`zev_channels_callback_failed` and returns `unavailable`. If the socket's
own access check raises before delivery or on a heartbeat, the socket
closes with code 1008 (4401 in action mode). Exceptions in the socket process log
`event => zev_websocket_callback_failed`, the
`callback` as `{Module, Function, Arity}` and the exception `class`. The reason
and stack trace are left out because they can hold the token or the identity,
so catch and log the cause inside your own callback when you need it.

Routes can opt into `close_codes => actions`. The default `legacy` uses
1008 for all policy failures. In action mode stop on malformed requests
(4400), check access over HTTP before signing in again (4401), reconnect
and rejoin after a missed join or credit deadline (4408), and back off
with jitter after exceeding a rate or refusal budget (4429). Handshake
rejections can appear as 1006 in browsers. Check session state before
a bounded retry. Standard codes and named-slot `ended` are unchanged.
A close code never establishes whether a write committed.

Send JSON objects in text messages. Here is a complete exchange from
the client's side, assuming the board accepts a refresh command.

```json
{"id":1,"op":"join","topic":"board","token":"ticket"}
{"id":2,"op":"refresh"}
{"seen":1}
{"id":3,"op":"leave"}
```

Complete the first join within ten seconds. Wait for a successful join before issuing commands. Replies carry `id`
and `ok`, plus `state` on join, application fields on command success, or
`error` on failure. Reserve `id`, `ok`, `error`, `slot`, `ended`, `topic`,
`seq` and `state` in command replies. A push carries `topic`, `state` and
a socket-wide `seq`. Send `seen` with that sequence after applying the
push. Only the latest view matters while credit is outstanding.

To share a connection, add the same `slot` (1–32 UTF-8 bytes) to every
message for a membership, including credits. Replies and pushes echo it.
All memberships use the same authenticated identity, even after leave.
Use positive integer IDs up to 9007199254740991, unique among outstanding
requests in a slot. Leave or disconnect terminates workers with pending
requests and discards outstanding replies. A named membership
that fails sends `{"slot":"name","ended":true}`. Failure of the unnamed
membership closes the connection. A missing reply can mean the command
committed. Rejoin and read fresh state before deciding what to do.

Each socket accepts eight memberships and 256 text messages per server
second. Each message can carry up to 4096 bytes in and 65536 bytes out.
Allow eight outstanding commands per membership and 16 pending requests
per socket, including joins. Excess requests return unavailable. Each socket
allows 16 authentication attempts in a rolling ten seconds. A new attempt
after three forbidden joins or beyond the rate limit closes with 1008 (4429 in action mode).
Limit new sockets at the trusted edge as well. A request times out
after 5 seconds. A missing credit after 15 seconds or revoked view access
closes the socket. The adapter sends pings every 25 seconds. Cowboy drops idle
connections after 60 seconds.
""".
-compile(warn_missing_doc).
-behaviour(cowboy_websocket).
-export([options/1, assets/0]).
-export([init/2, websocket_init/1, websocket_handle/2, websocket_info/2, terminate/3]).
-export([format_report/1]).

-doc """
Authenticate the token supplied on each join. Return a stable identity
for the principal. Include enough information to recheck current access
in `authorize/3`. Avoid retaining the raw token or returning it to clients.
An exception counts as `{error, forbidden}` and is logged without its reason.
""".
-callback authenticate(Token :: binary()) -> {ok, Identity :: term()} | {error, forbidden}.

-record(socket, {handler, credentials = token, close_codes = legacy, identity = unbound, slots = #{}, seq = 0, second, count = 0, attempts = [], refused = 0}).
-record(member, {pid, watch, topic, identity, joining, requests = #{}, credit = none}).

-define(RESERVED_FIELDS, [id, ok, error, slot, ended, topic, seq, state,
    ~"id", ~"ok", ~"error", ~"slot", ~"ended", ~"topic", ~"seq", ~"state"]).

-doc """
Read the bundled browser ES module for the v1 protocol. Serve the returned
bytes as JavaScript or copy the file from `priv` with its `zev-socket.d.ts`
types. The client uses named slots, acknowledges applied state, and never
replays unanswered commands. An outcome with `ok: null` needs reconciliation.
""".
-spec assets() -> #{binary() => binary()}.
assets() ->
    {ok, Script} = file:read_file(filename:join(code:priv_dir(zev_websocket), "zev-socket.js")),
    #{~"zev-socket.js" => Script}.

-doc """
Check a route's options and return them unchanged. Call it where you build the
route table so that a mistake fails at startup.

- `handler` (required): a module exporting `authenticate/1` and the
  `zev_channels` callbacks `authorize/3`, `init/3`, `view/1` and
  `handle_request/2`. The module must be on the code path.
- `origins` (default `[]`): a list of binaries such as
  `[~"https://board.example"]`. A browser's Origin header must equal one of
  them exactly. Only token mode permits a missing Origin.
- `close_codes` (default `legacy`): `actions` opts into private close codes.

Raises `{invalid_option, websocket, Key, Reason}` with one of these pairs. The
error never includes the supplied value.

- `options`, `expected_map`
- `options`, `{unknown_keys, SortedKeys}`
- `handler`, `required`
- `handler`, `expected_channel_module`
- `origins`, `expected_binary_list`
- `close_codes`, `expected_legacy_or_actions`
""".
-spec options(#{handler := module(), origins => [binary()], close_codes => legacy | actions}) ->
    #{handler := module(), origins => [binary()], close_codes => legacy | actions}.
options(Options) when is_map(Options) ->
    case lists:sort(maps:keys(maps:without([handler, origins, close_codes], Options))) of
        [] -> ok;
        Unknown -> invalid(options, {unknown_keys, Unknown})
    end,
    case Options of
        #{handler := Mod} ->
            require(is_atom(Mod) andalso channel(Mod), handler, expected_channel_module);
        _ -> invalid(handler, required)
    end,
    require(binaries(maps:get(origins, Options, [])), origins, expected_binary_list),
    require(lists:member(maps:get(close_codes, Options, legacy), [legacy, actions]),
        close_codes, expected_legacy_or_actions),
    Options;
options(_) -> invalid(options, expected_map).

channel(Mod) ->
    _ = code:ensure_loaded(Mod),
    lists:all(fun({Function, Arity}) -> erlang:function_exported(Mod, Function, Arity) end,
        [{authenticate, 1}, {authorize, 3}, {init, 3}, {view, 1}, {handle_request, 2}]).

binaries([Binary | Rest]) when is_binary(Binary) -> binaries(Rest);
binaries([]) -> true;
binaries(_) -> false.

require(true, _, _) -> ok;
require(false, Key, Reason) -> invalid(Key, Reason).

%% error/1 records arities, never argument values, in the stack trace.
invalid(Key, Reason) -> error({invalid_option, websocket, Key, Reason}).

-doc false.
%% Match nothing in the head: a failed match would put the request, with its
%% Cookie and Authorization headers, into the exception Cowboy logs.
init(Req, {session, Principal, Options}) ->
    %% This form is for a server-side session principal only. Require an
    %% explicit allowed browser origin and refuse a second credential.
    case {cowboy_req:header(~"origin", Req), cowboy_req:header(~"authorization", Req)} of
        {Origin, undefined} when is_binary(Origin), Origin =/= <<>>, Origin =/= ~"null" ->
            open(Req, Options, {session, Principal});
        _ -> {ok, cowboy_req:reply(403, Req), none}
    end;
init(Req, Options) -> open(Req, Options, token).

open(Req, Options, Credentials) ->
    #{handler := Mod} = options(Options),
    Origin = cowboy_req:header(~"origin", Req),
    case Origin =:= undefined orelse lists:member(Origin, maps:get(origins, Options, [])) of
        true ->
            {cowboy_websocket, Req, #socket{handler = Mod, credentials = Credentials,
                close_codes = maps:get(close_codes, Options, legacy)},
                #{max_frame_size => 4096, idle_timeout => 60000}};
        false -> {ok, cowboy_req:reply(403, Req), none}
    end.

-doc false.
websocket_init(S) ->
    %% Cowboy has handed this process to the WebSocket. Protect token
    %% frames before handling the first join.
    process_flag(sensitive, true),
    erlang:send_after(10000, self(), authenticate),
    erlang:send_after(25000, self(), heartbeat),
    {[], S}.

-doc false.
websocket_handle({text, Data}, S) ->
    Second = erlang:monotonic_time(second),
    N = case S#socket.second of Second -> S#socket.count + 1; _ -> 1 end,
    case N > 256 of
        true -> policy(4429, S);
        false ->
            try json:decode(Data, ok, #{object_finish => fun object/2}) of
                {Frame, ok, <<>>} -> frame(Frame, S#socket{second = Second, count = N});
                _ -> close(1007, S)
            catch error:_ -> close(1007, S) end
    end;
websocket_handle({binary, _}, S) -> close(1003, S);
websocket_handle(_, S) -> {[], S}.

%% Reject ambiguous objects, including duplicate IDs or credentials.
object(Pairs, Acc) ->
    Map = maps:from_list(Pairs),
    true = map_size(Map) =:= length(Pairs),
    {Map, Acc}.

frame(#{~"slot" := Slot} = Frame, S) ->
    case is_binary(Slot) andalso byte_size(Slot) > 0 andalso byte_size(Slot) =< 32 of
        true -> handle(Slot, maps:remove(~"slot", Frame), S);
        false -> policy(4400, S)
    end;
frame(Frame, S) -> handle(default, Frame, S).

handle(Slot, #{~"seen" := Seq} = Frame, S = #socket{slots = Slots})
        when map_size(Frame) =:= 1, is_integer(Seq), Seq > 0 ->
    case Slots of
        #{Slot := M = #member{credit = {Seq, Ref, Timer}}} ->
            erlang:cancel_timer(Timer),
            zev_channels:seen(M#member.pid, Ref),
            {[], put_member(Slot, M#member{credit = none}, S)};
        _ -> {[], S}
    end;
handle(_, #{~"seen" := _}, S) -> policy(4400, S);
handle(Slot, #{~"id" := Id} = Frame, S = #socket{slots = Slots})
        when is_integer(Id), Id > 0, Id =< 9007199254740991 ->
    case maps:get(Slot, Slots, none) of
        #member{requests = #{Id := _}} -> policy(4400, S);
        M -> request(Slot, Id, maps:remove(~"id", Frame), M, S)
    end;
handle(_, _, S) -> policy(4400, S).

request(Slot, Id, #{~"op" := ~"join", ~"topic" := Topic} = Frame,
        none, S = #socket{credentials = Credentials})
        when is_binary(Topic), Topic =/= <<>> ->
    Token = maps:get(~"token", Frame, missing),
    case {Credentials, Token} of
        {token, Value} when is_binary(Value), Value =/= <<>> ->
            admit(Slot, Id, Topic, {token, Value}, Frame, S);
        {{session, _}, missing} ->
            admit(Slot, Id, Topic, Credentials, Frame, S);
        _ -> reject(Slot, Id, invalid, S)
    end;
request(Slot, Id, #{~"op" := ~"leave"} = Frame, #member{joining = false}, S)
        when map_size(Frame) =:= 1 ->
    send(Slot, #{id => Id, ok => true}, drop(Slot, S));
request(Slot, Id, #{~"op" := Op} = Frame, M = #member{joining = false, requests = Pending}, S)
        when is_binary(Op), Op =/= <<>>, Op =/= ~"join", Op =/= ~"leave",
            not is_map_key(~"token", Frame), not is_map_key(~"topic", Frame) ->
    case map_size(Pending) >= 8 orelse full(S) of
        true -> reject(Slot, Id, unavailable, S);
        false ->
            zev_channels:request_async(M#member.pid, Id, Frame),
            {[], track(Slot, Id, M, S)}
    end;
request(Slot, Id, _, _, S) -> reject(Slot, Id, invalid, S).

admit(Slot, Id, Topic, Token, Frame, S = #socket{slots = Slots}) ->
    case map_size(Slots) >= 8 orelse full(S) of
        true -> reject(Slot, Id, unavailable, S);
        false -> authenticate(Slot, Id, Topic, Token, Frame, S)
    end.

%% Derive outstanding work from the eight slots. Dropping a generation
%% or completing a reply releases its budget without a second counter.
full(#socket{slots = Slots}) ->
    lists:sum([map_size(M#member.requests) || _ := M <- Slots]) >= 16.

authenticate(Slot, Id, Topic, Token, Frame, S = #socket{handler = Mod, attempts = Times, refused = N}) ->
    Now = erlang:monotonic_time(millisecond),
    Recent = [T || T <- Times, T > Now - 10000],
    case N >= 3 orelse length(Recent) >= 16 of
        true -> policy(4429, S);
        false ->
            Next = S#socket{attempts = [Now | Recent]},
            try principal(Mod, Token) of
                {ok, Identity} ->
                    Params = maps:without([~"op", ~"topic", ~"token"], Frame),
                    join(Slot, Id, Identity, Topic, Params, Next);
                _ -> refused(Slot, Id, forbidden, Next)
            catch Class:_ ->
                raised(Mod, authenticate, 1, Class),
                refused(Slot, Id, forbidden, Next)
            end
    end.

principal(Mod, {token, Token}) -> Mod:authenticate(Token);
principal(_, {session, Principal}) -> {ok, Principal}.

refused(Slot, Id, forbidden, S = #socket{refused = N}) ->
    reject(Slot, Id, forbidden, S#socket{refused = N + 1});
refused(Slot, Id, Reason, S) -> reject(Slot, Id, Reason, S).

join(Slot, Id, Identity, Topic, Params, S = #socket{handler = Mod}) ->
    case same_identity(Identity, S) of
        false -> refused(Slot, Id, forbidden, S);
        true ->
            case zev_channels:join_async(Mod, Identity, Topic, Params) of
                {ok, Pid} ->
                    M = #member{pid = Pid, watch = monitor(process, Pid), topic = Topic,
                        identity = Identity, joining = Id},
                    {[], track(Slot, Id, M, S)};
                {error, unavailable} -> reject(Slot, Id, unavailable, S)
            end
    end.

%% A pending join reserves the identity. Only a successful join pins it.
same_identity(Identity, #socket{identity = unbound, slots = Slots}) ->
    lists:all(fun(M) -> M#member.identity =:= Identity end, maps:values(Slots));
same_identity(Identity, #socket{identity = {bound, Bound}}) -> Identity =:= Bound.

track(Slot, Id, M = #member{requests = Pending}, S) ->
    Timer = erlang:start_timer(5000, self(), {request, Slot, Id}),
    put_member(Slot, M#member{requests = Pending#{Id => Timer}}, S).

put_member(Slot, M, S = #socket{slots = Slots}) ->
    S#socket{slots = Slots#{Slot => M}}.

drop(Slot, S = #socket{slots = Slots}) ->
    {M, Rest} = maps:take(Slot, Slots),
    demonitor(M#member.watch, [flush]),
    stop(M),
    maps:foreach(fun(_, T) -> erlang:cancel_timer(T) end, M#member.requests),
    case M#member.credit of
        {_, _, Timer} -> erlang:cancel_timer(Timer);
        none -> ok
    end,
    S#socket{slots = Rest}.

%% A worker may be blocked in a view even with no requests outstanding.
%% Its monitored resources are reclaimed on process exit.
stop(#member{pid = Pid}) -> exit(Pid, kill).

-doc false.
terminate(_, _, #socket{slots = Slots}) ->
    zev_metrics:add(websocket_disconnects, 1),
    maps:foreach(fun(_, M) -> stop(M) end, Slots);
terminate(_, _, _) -> ok.

-doc false.
websocket_info(authenticate, S = #socket{identity = unbound}) -> policy(4408, S);
websocket_info(heartbeat, S = #socket{slots = Slots}) ->
    case lists:all(fun(M) -> M#member.joining =/= false orelse allowed(M, S) end, maps:values(Slots)) of
        true ->
            erlang:send_after(25000, self(), heartbeat),
            {[ping], S};
        false -> policy(4401, S)
    end;
websocket_info({zev_channel, Pid, Msg}, S) -> dispatch(Pid, Msg, S);
websocket_info({'DOWN', Ref, process, Pid, _}, S) -> dispatch(Pid, {down, Ref}, S);
websocket_info({timeout, Timer, {request, Slot, Id}}, S = #socket{slots = Slots}) ->
    case Slots of
        #{Slot := #member{requests = #{Id := Timer}}} -> ended(Slot, S);
        _ -> {[], S}
    end;
websocket_info({timeout, Timer, {credit, Slot}}, S = #socket{slots = Slots}) ->
    case Slots of
        #{Slot := #member{credit = {_, _, Timer}}} -> policy(4408, S);
        _ -> {[], S}
    end;
websocket_info(_, S) -> {[], S}.

%% The process identifies the generation, including when a slot is reused.
dispatch(Pid, Msg, S = #socket{slots = Slots}) ->
    case [{K, M} || K := M <- Slots, M#member.pid =:= Pid] of
        [{Slot, M}] -> event(Msg, Slot, M, S);
        [] -> {[], S}
    end.

event({down, Ref}, Slot, #member{watch = Ref}, S) -> ended(Slot, S);
event(revoked, _, _, S) -> policy(4401, S);
event({joined, {error, Reason}}, Slot, #member{joining = Id}, S) when is_integer(Id), is_atom(Reason) ->
    refused(Slot, Id, Reason, drop(Slot, S));
event({joined, {ok, View}}, Slot, M = #member{joining = Id, identity = Identity}, S)
        when is_integer(Id), is_map(View) ->
    reply(Slot, Id, #{state => View}, M#member{joining = false}, S#socket{identity = {bound, Identity}});
event({reply, Id, Result}, Slot, M = #member{joining = false, requests = Requests}, S)
        when is_map_key(Id, Requests) ->
    case Result of
        {error, Reason} when is_atom(Reason) -> reply(Slot, Id, {error, Reason}, M, S);
        {ok, Fields} when is_map(Fields) ->
            case maps:with(?RESERVED_FIELDS, Fields) of
                Reserved when map_size(Reserved) =:= 0 -> reply(Slot, Id, Fields, M, S);
                _ -> ended(Slot, S)
            end;
        _ -> ended(Slot, S)
    end;
event({view, Ref, View}, Slot, M = #member{joining = false, credit = none}, S)
        when is_reference(Ref), is_map(View) ->
    Seq = S#socket.seq + 1,
    Timer = erlang:start_timer(15000, self(), {credit, Slot}),
    Next = M#member{credit = {Seq, Ref, Timer}},
    deliver(Slot, #{topic => M#member.topic, seq => Seq, state => View}, Next, S#socket{seq = Seq});
event({down, _}, _, _, S) -> {[], S};
event(_, Slot, _, S) -> ended(Slot, S).

reply(Slot, Id, Result, M, S) ->
    {Timer, Rest} = maps:take(Id, M#member.requests),
    erlang:cancel_timer(Timer),
    Frame = case Result of
        {error, Reason} -> #{id => Id, ok => false, error => Reason};
        Fields -> Fields#{id => Id, ok => true}
    end,
    deliver(Slot, Frame, M#member{requests = Rest}, S).

allowed(#member{identity = Identity, topic = Topic}, #socket{handler = Mod}) ->
    try Mod:authorize(Identity, Topic, view) =:= true
    catch Class:_ ->
        raised(Mod, authorize, 3, Class),
        false
    end.

%% The client cannot tell a failed lookup from a refused credential, so the
%% operator must. Log fixed fields only: the reason and stack trace can carry
%% the token or the identity.
raised(Mod, Function, Arity, Class) ->
    logger:error(#{event => zev_websocket_callback_failed,
        callback => {Mod, Function, Arity}, class => Class},
        #{zev_component => websocket, report_cb => fun ?MODULE:format_report/1}).

-doc false.
format_report(#{callback := {Mod, Function, Arity}, class := Class}) ->
    {"WebSocket callback ~ts:~ts/~B raised (~ts) and the client was refused. "
     "The reason is not logged because it can hold credentials.",
        [Mod, Function, Arity, Class]}.

deliver(Slot, Frame, M, S) ->
    case allowed(M, S) of
        true -> send(Slot, Frame, put_member(Slot, M, S));
        false -> policy(4401, S)
    end.

ended(default, S) -> close(1011, S);
ended(Slot, S) -> send(Slot, #{ended => true}, drop(Slot, S)).

reject(Slot, Id, Error, S) ->
    send(Slot, #{id => Id, ok => false, error => Error}, S).

send(Slot, Map, S) ->
    Frame = case Slot of default -> Map; _ -> Map#{slot => Slot} end,
    try json:encode(Frame, fun encode/2) of
        Data ->
            case iolist_size(Data) of
                Bytes when Bytes =< 65536 ->
                    zev_metrics:add(websocket_bytes, Bytes),
                    {[{text, Data}], S};
                _ -> ended(Slot, S)
            end
    catch error:_ -> ended(Slot, S) end.

%% Distinct Erlang keys can have the same JSON spelling, even inside a list.
encode(Map, Encode) when is_map(Map) -> json:encode_map_checked(Map, Encode);
encode(Value, Encode) -> json:encode_value(Value, Encode).

policy(Code, #socket{close_codes = actions} = S) -> close(Code, S);
policy(_, S) -> close(1008, S).

close(Code, S) -> {[{close, Code, <<>>}], S}.
