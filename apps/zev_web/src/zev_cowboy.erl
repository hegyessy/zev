%% The only module that knows Cowboy's request representation.
-module(zev_cowboy).
-moduledoc """
Serve compiled `zev_web` apps over cleartext Cowboy HTTP; default loopback:8080.

Start `zev_web`, then `start/3`, or supervise `child_spec/3`. Deployment supplies
TLS termination. Bounds request bodies before application middleware; translates
responses, cookies and experimental SSE to Cowboy.
""".
-compile(warn_missing_doc).
-behaviour(cowboy_middleware).
-export([start/3, stop/1, addr/1, child_spec/3, execute/2]).

-doc """
Starts a named cleartext listener: `{ok, Pid}` or `{error, Reason}`.

`App`: compiled `zev_web` app. Defaults: `ip => {127,0,0,1}`, `port => 8080`
(0 assigns a port), `max_body_bytes => 1048576` (nonnegative),
`body_timeout_ms => 5000`, `idle_timeout_ms => 15000`, `max_connections => 1024`.
Timeouts/count must be positive integers. `early_error_headers` takes request
headers and returns response headers; default empty. Unknown options raise
`{unknown_options, Keys}`; invalid values fail validation or listener startup.

Total body-read deadline returns 408; byte overflow returns 413, before the
pipeline. `early_error_headers` decorates those responses, not failures of
Cowboy's separate fixed header-parser limits. Start `zev_web` and dependencies
before listeners.
""".
-spec start(term(), zev_web:app(), map()) -> {ok, pid()} | {error, term()}.
start(Name, App, Options) ->
    {Transport, Protocol} = options(App, Options),
    cowboy:start_clear(Name, Transport, Protocol).

-doc "Stops the named listener through Cowboy; returns `ok` or `{error, Reason}`.".
-spec stop(term()) -> ok | {error, term()}.
stop(Name) -> cowboy:stop_listener(Name).

%% Listener inspection belongs to the same adapter as binding and shutdown.
-doc """
Returns Ranch's bound `{IP, Port}`, local-socket address or `{undefined, undefined}`
according to listener state; unknown-listener errors follow Ranch.
Use after `start/3`, especially with `port => 0`.
""".
-spec addr(term()) -> {inet:ip_address(), inet:port_number()} |
    {local, binary()} | {undefined, undefined}.
addr(Name) -> ranch:get_addr(Name).

-doc """
Returns a Ranch listener child specification using `start/3` options.

Supervise after dependencies start; use distinct listener names. Validates
options without binding; the supervisor owns startup/restart.
""".
-spec child_spec(term(), zev_web:app(), map()) -> supervisor:child_spec().
child_spec(Name, App, Options) ->
    {Transport, Protocol} = options(App, Options),
    ranch:child_spec(Name, ranch_tcp, Transport, cowboy_clear, Protocol).

options(App, Options) when is_function(App, 1) ->
    Allowed = [port, ip, max_body_bytes, body_timeout_ms, idle_timeout_ms, max_connections, early_error_headers],
    case maps:keys(maps:without(Allowed, Options)) of
        [] -> ok;
        Unknown -> error({unknown_options, Unknown})
    end,
    MaxBody = maps:get(max_body_bytes, Options, 1048576),
    Timeout = maps:get(body_timeout_ms, Options, 5000),
    IdleTimeout = maps:get(idle_timeout_ms, Options, 15000),
    MaxConnections = maps:get(max_connections, Options, 1024),
    EarlyErrorHeaders = maps:get(early_error_headers, Options, fun(_) -> #{} end),
    true = is_integer(MaxBody) andalso MaxBody >= 0,
    true = is_integer(Timeout) andalso Timeout > 0,
    true = is_integer(IdleTimeout) andalso IdleTimeout > 0,
    true = is_integer(MaxConnections) andalso MaxConnections > 0,
    true = is_function(EarlyErrorHeaders, 1),
    Transport = #{connection_type => supervisor, num_acceptors => 10,
        num_conns_sups => 1, max_connections => MaxConnections,
        socket_opts => [{ip, maps:get(ip, Options, {127, 0, 0, 1})},
                        {port, maps:get(port, Options, 8080)}]},
    Protocol = #{connection_type => supervisor, protocols => [http],
        middlewares => [?MODULE],
        env => #{app => App, max_body_bytes => MaxBody, body_timeout_ms => Timeout,
                 early_error_headers => EarlyErrorHeaders},
        max_request_line_length => 8192, max_headers => 64,
        max_header_name_length => 128, max_header_value_length => 8192,
        max_skip_body_length => 0, request_timeout => 5000, idle_timeout => IdleTimeout},
    {Transport, Protocol}.

-doc false.
execute(Req0, #{app := App, max_body_bytes := Limit, body_timeout_ms := Timeout} = Env) ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    case read_body(Req0, Limit, Deadline) of
        {ok, Body, Req1} ->
            Request = zev_web:request(cowboy_req:method(Req1), cowboy_req:path(Req1),
                #{headers => cowboy_req:headers(Req1), body => Body,
                  query_string => cowboy_req:qs(Req1)}),
            reply(zev_web:handle(App, Request), Req1, Env);
        {error, Status, Req1} ->
            Body = case Status of
                413 -> <<"Payload Too Large">>;
                408 -> <<"Request Timeout">>
            end,
            Response = zev_http:header(<<"x-content-type-options">>, <<"nosniff">>,
                zev_http:text(Status, Body)),
            EarlyErrorHeaders = maps:get(early_error_headers, Env),
            Headers = EarlyErrorHeaders(cowboy_req:headers(Req1)),
            reply(maps:fold(fun zev_http:header/3, Response, Headers), Req1, Env)
    end.

read_body(Req, Limit, Deadline) ->
    case cowboy_req:body_length(Req) of
        Length when is_integer(Length), Length > Limit -> {error, 413, Req};
        _ -> read_chunks(Req, Limit, Deadline, [])
    end.

read_chunks(Req, Remaining, Deadline, Chunks) ->
    TimeLeft = Deadline - erlang:monotonic_time(millisecond),
    case TimeLeft > 0 of
        false -> {error, 408, Req};
        true ->
            try cowboy_req:read_body(Req, #{length => min(Remaining + 1, 65536),
                period => TimeLeft, timeout => TimeLeft}) of
                {_, Chunk, Req1} when byte_size(Chunk) > Remaining ->
                    {error, 413, Req1};
                {ok, Chunk, Req1} ->
                    {ok, iolist_to_binary(lists:reverse([Chunk | Chunks])), Req1};
                {more, Chunk, Req1} ->
                    read_chunks(Req1, Remaining - byte_size(Chunk), Deadline, [Chunk | Chunks])
            catch
                exit:timeout -> {error, 408, Req}
            end
    end.

reply(#{status := Status, headers := Headers, body := Body} = Response, Req0, Env) ->
    Req = maps:fold(fun(Name, {Value, Options}, Acc) ->
        cowboy_req:set_resp_cookie(Name, Value, Acc, Options)
    end, Req0, maps:get(cookies, Response, #{})),
    %% Cowboy suppresses the body of HEAD responses while retaining its length.
    case maps:is_key(stream, Response) andalso cowboy_req:method(Req) =/= <<"HEAD">> of
        true -> zev_cowboy_sse:start(Response, Req, Env);
        false -> {stop, cowboy_req:reply(Status, Headers, Body, Req)}
    end.
