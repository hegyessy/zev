%% Disposable loopback fixture. The owner serializes moves and remembers the
%% revision. HTTP and both socket routes use this one board.
-module(board_demo).
-moduledoc false.
-behaviour(gen_server).
-behaviour(zev_channels).
-export([run/0, authenticate/1, authorize/3, init/3, view/1, handle_request/2]).
-export([init/1, handle_call/3, handle_info/2, handle_cast/2, format_status/1]).

run() ->
    {ok, _} = application:ensure_all_started(zev_websocket),
    {ok, _} = application:ensure_all_started(zev_web),
    {ok, Store} = zev_session_memory:start_link(#{}),
    Key = binary:encode_hex(crypto:strong_rand_bytes(24)),
    {ok, _} = gen_server:start_link({local, ?MODULE}, ?MODULE, Key, []),
    Session = fun(Ctx, Next) ->
        Load = zev_session:middleware(#{namespace => ~"one-port", origin => origin(),
            development_http => true, store => {zev_session_memory, Store}}),
        Load(Ctx, Next)
    end,
    App = zev_web:compile([
        {get, ~"/", fun(_) -> zev_http:html(~"<!doctype html><title>Test board</title>") end},
        {post, ~"/login", [Session], fun login/1},
        {post, ~"/logout", [Session], fun logout/1},
        {get, ~"/board", [Session], fun board/1},
        {get, ~"/socket", [fun admit/2, Session], fun session_socket/1},
        {get, ~"/native", [fun admit/2], fun native_socket/1}
    ]),
    {ok, _} = zev_cowboy:start(?MODULE, App, #{port => 0}),
    {origin(), Key}.

origin() ->
    {{127,0,0,1}, Port} = zev_cowboy:addr(?MODULE),
    <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>.

same_origin(#{request := #{headers := H}}) ->
    maps:get(~"origin", H, undefined) =:= origin().

login(#{request := #{body := Key}} = Ctx) ->
    case same_origin(Ctx) andalso authenticate(Key) =:= {ok, native} of
        true -> zev_session:renew(#{user => editor}, zev_http:json(#{ok => true}));
        false -> zev_http:text(403, ~"Denied")
    end.

logout(Ctx) ->
    case same_origin(Ctx) of
        true -> zev_session:clear(zev_http:json(#{ok => true}));
        false -> zev_http:text(403, ~"Denied")
    end.

board(Ctx) ->
    case zev_session:get(user, Ctx) of
        editor -> zev_http:json(gen_server:call(?MODULE, read));
        _ -> zev_http:text(401, ~"Sign in")
    end.

session_socket(#{request := #{headers := H}} = Ctx) ->
    case {zev_session:get(user, Ctx), same_origin(Ctx), maps:is_key(~"authorization", H)} of
        {editor, true, false} ->
            Identity = {editor, zev_session:guard(Ctx)},
            Options = zev_websocket:options(#{handler => ?MODULE, origins => [origin()]}),
            zev_cowboy:websocket(Ctx, zev_websocket, {session, Identity, Options});
        {undefined, _, _} -> zev_http:text(401, ~"Sign in");
        _ -> zev_http:text(403, ~"Denied")
    end.

native_socket(#{request := #{headers := H}} = Ctx) ->
    case maps:with([~"origin", ~"cookie", ~"authorization"], H) of
        None when map_size(None) =:= 0 -> zev_cowboy:websocket(Ctx, zev_websocket, #{handler => ?MODULE});
        _ -> zev_http:text(403, ~"Use a join token")
    end.

%% Reserve only after session middleware has committed successfully.
admit(#{request := Request} = Ctx, Next) ->
    case Next(Ctx) of
        #{status := 101} = Response ->
            Conn = maps:get(websocket_connection, Request),
            case gen_server:call(?MODULE, {reserve, Conn}) of
                ok -> zev_http:header(~"x-board", ~"ready", Response);
                full -> zev_http:header(~"cache-control", ~"no-store",
                    zev_http:text(429, ~"Socket capacity reached"))
            end;
        Other -> Other
    end.

authenticate(Key) -> gen_server:call(?MODULE, {authenticate, Key}).
authorize(native, ~"board", _) -> true;
authorize({editor, Guard}, ~"board", _) -> Guard();
authorize(_, _, _) -> false.

init(Identity, ~"board", _) -> {ok, Identity, #{topics => [board]}}.
view(Identity) -> {gen_server:call(?MODULE, read), Identity}.
handle_request(#{~"op" := ~"move", ~"revision" := Revision, ~"column" := Column} = Frame, Identity)
        when Column =:= ~"doing"; Column =:= ~"done" ->
    case gen_server:call(?MODULE, {move, Identity, Revision, Column}) of
        {ok, State} ->
            case maps:get(~"lose_reply", Frame, false) of
                true -> exit(simulated_reply_loss);
                _ -> {ok, #{board => State}, Identity}
            end;
        {error, Reason} -> {error, Reason, Identity}
    end;
handle_request(_, Identity) -> {error, invalid, Identity}.

init(Key) -> {ok, #{key => Key, connections => #{}, board => #{revision => 0, column => todo}}}.
handle_call({authenticate, Key}, _, #{key := Key} = S) -> {reply, {ok, native}, S};
handle_call({authenticate, _}, _, S) -> {reply, {error, forbidden}, S};
handle_call({reserve, Pid}, _, #{connections := C} = S) when map_size(C) < 2 ->
    Ref = monitor(process, Pid),
    {reply, ok, S#{connections := C#{Ref => Pid}}};
handle_call({reserve, _}, _, S) -> {reply, full, S};
handle_call(read, _, #{board := Board} = S) -> {reply, Board, S};
handle_call({move, Identity, Expected, Column}, _, #{board := #{revision := V}} = S) ->
    case authorize(Identity, ~"board", view) of
        false -> {reply, {error, forbidden}, S};
        true when Expected =/= V -> {reply, {error, conflict}, S};
        true ->
            Next = #{revision => V + 1, column => Column},
            ok = zev_events:publish(board),
            {reply, {ok, Next}, S#{board := Next}}
    end.

handle_info({'DOWN', Ref, process, _, _}, #{connections := C} = S) ->
    {noreply, S#{connections := maps:remove(Ref, C)}};
handle_info(_, S) -> {noreply, S}.
handle_cast(_, S) -> {noreply, S}.
format_status(Status) -> Status#{state => redacted, message => redacted, reason => redacted}.
