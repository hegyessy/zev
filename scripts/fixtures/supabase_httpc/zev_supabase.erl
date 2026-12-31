-module(zev_supabase).
-moduledoc "Isolated httpc evaluation prototype; never loaded by a production package.".
-compile(warn_missing_doc).
-export([new/1, key_type/1, request/6]).
-export_type([client/0]).
-doc "Opaque reusable HTTPS origin, credential and request limits.".
-opaque client() :: map().

-doc """
Builds a reusable client without making a request.

Required: `url`, a binary HTTPS origin without credentials, query, fragment or
non-root path; `key`, a nonempty `sb_publishable_` or `sb_secret_` key. Legacy JWT
keys are rejected. Positive integer options: `timeout` (5000 ms per complete
request), `max_body` (1048576 bytes).

TLS verifies hostname and system certificate authorities. Replace that trust
source with either `cacerts` (nonempty list of DER binaries) or `cacertfile`
(existing PEM path). Invalid/unknown configuration raises
`{invalid_option, supabase, Key, Reason}`. `Key` identifies the setting;
`Reason` describes its requirement without including the supplied value. Unknown
keys report `options, unknown_keys` without printing the keys. The credential
closure prevents ordinary term printing; the client remains a trusted server value.
""".
-spec new(map()) -> client().
new(Config) when is_map(Config) ->
    Allowed = [url, key, timeout, max_body, cacerts, cacertfile],
    require(map_size(maps:without(Allowed, Config)) =:= 0, options, unknown_keys),
    URL = required(Config, url),
    URI = origin(URL),
    Key = required(Config, key),
    require(valid_key(Key), key, expected_supabase_key),
    Timeout = maps:get(timeout, Config, 5000),
    MaxBody = maps:get(max_body, Config, 1048576),
    require(is_integer(Timeout) andalso Timeout > 0, timeout, expected_positive_integer),
    require(is_integer(MaxBody) andalso MaxBody > 0, max_body, expected_positive_integer),
    Trust = trust(Config),
    %% Ordinary term formatting should not print the configured credential.
    #{host => maps:get(host, URI), port => maps:get(port, URI, 443),
      key => fun() -> Key end, timeout => Timeout, max_body => MaxBody, trust => Trust};
new(_) -> invalid(options, expected_map).

required(Config, Key) ->
    case maps:find(Key, Config) of
        {ok, Value} -> Value;
        error -> invalid(Key, required)
    end.
require(true, _, _) -> ok;
require(false, Key, Reason) -> invalid(Key, Reason).
invalid(Key, Reason) -> error({invalid_option, supabase, Key, Reason}, []).

origin(URL) ->
    require(is_binary(URL) andalso printable(URL), url, expected_https_origin),
    %% URI parsing is a trust boundary: parser exceptions can contain the URL.
    Parsed = try uri_string:parse(URL) catch _:_ -> invalid_uri end,
    case Parsed of
        #{scheme := ~"https", host := Host} = URI when is_binary(Host), byte_size(Host) > 0 ->
            Port = maps:get(port, URI, 443),
            Valid = not maps:is_key(userinfo, URI) andalso not maps:is_key(query, URI)
                andalso not maps:is_key(fragment, URI)
                andalso lists:member(maps:get(path, URI, <<>>), [<<>>, ~"/"])
                andalso is_integer(Port) andalso Port > 0 andalso Port < 65536,
            require(Valid, url, expected_https_origin), URI;
        _ -> invalid(url, expected_https_origin)
    end.

%% Inspect the kind of configured credential without returning its value.
-doc "Returns `publishable` or `secret` without returning the configured key; invalid clients raise `{invalid_supabase_config, configuration}`.".
-spec key_type(client()) -> publishable | secret.
key_type(Client) ->
    try
        case (maps:get(key, Client))() of
            <<"sb_publishable_", _/binary>> -> publishable;
            <<"sb_secret_", _/binary>> -> secret
        end
    catch _:_ -> error({invalid_supabase_config, configuration}, []) end.

trust(#{cacerts := Certs} = Config) ->
    require(not maps:is_key(cacertfile, Config), cacerts, {conflicts_with, cacertfile}),
    require(Certs =/= [] andalso binary_list(Certs),
        cacerts, expected_nonempty_binary_list),
    [{cacerts, Certs}];
trust(#{cacertfile := File}) ->
    %% Filesystem path conversion can raise exceptions containing the input.
    Exists = case is_list(File) orelse is_binary(File) of
        true -> try filelib:is_regular(File) catch _:_ -> false end;
        false -> false
    end,
    require(Exists, cacertfile, expected_existing_pem_path),
    [{cacertfile, File}];
trust(_) -> system.

binary_list([]) -> true;
binary_list([Bin | Rest]) when is_binary(Bin) -> binary_list(Rest);
binary_list(_) -> false.

valid_key(<<"sb_publishable_", Rest/binary>>) -> printable(Rest);
valid_key(<<"sb_secret_", Rest/binary>>) -> printable(Rest);
valid_key(_) -> false.

printable(Bin) when is_binary(Bin), byte_size(Bin) > 0 ->
    lists:all(fun(C) -> C > 32 andalso C < 127 end, binary_to_list(Bin));
printable(_) -> false.

-doc """
Evaluation-only implementation of the production request/6 contract.

The deadline includes setup and JSON work. Requests use a dedicated supervised
inets profile with cookies disabled and a fresh connection for each request.
The profile lives until the isolated evaluation VM or its inets service stops.
Redirects, Retry-After retries and proxy use are disabled. TLS verifies trust
and hostname.

Async full results retain the HTTP status. OTP 28's streaming API omits status
and only streams 200/206, so this candidate deliberately buffers responses in
httpc. max_body rejects an oversized delivered body; it is NOT an in-flight
memory limit. The evaluation runner measures that limitation separately.
""".
-spec request(client(), get | post | patch | put | delete, binary(),
    [{binary(), binary()}], anonymous | server | {user, binary()}, term()) ->
    {ok, integer(), term()} | {error, unavailable | invalid_response | response_too_large}.
request(Client, Method, Path, Query, Auth, Body) ->
    try
        Deadline = erlang:monotonic_time(millisecond) + maps:get(timeout, Client),
        Caller = self(),
        Reply = alias([reply]),
        {Guard, Monitor} = spawn_monitor(fun() ->
            guard(Caller, Reply, Deadline,
                fun(Owner) -> perform(Owner, Client, Method, Path, Query, Auth, Body, Deadline) end)
        end),
        try
            receive
                {Reply, Result} -> Result;
                {'DOWN', Monitor, process, Guard, _} -> {error, unavailable}
            after remaining(Deadline) ->
                Guard ! cancel,
                {error, unavailable}
            end
        after
            unalias(Reply),
            %% Deactivation drops future replies, not one already delivered.
            receive {Reply, _} -> ok after 0 -> ok end,
            erlang:demonitor(Monitor, [flush])
        end
    catch _:_ -> {error, unavailable} end.

%% Keep construction pure. Startup is lazy and is counted against the request's
%% deadline. Inets owns this dedicated profile, separate from its default one.
profile() ->
    {ok, _} = application:ensure_all_started(inets),
    case inets:start(httpc, [{profile, zev_supabase_httpc_evaluation}]) of
        {ok, _} -> ok;
        {error, {already_started, _}} -> ok
    end,
    Profile = zev_supabase_httpc_evaluation,
    ok = httpc:set_options([{cookies, disabled}], Profile),
    %% No proxy defaults are inherited from the shared profile. OTP 28's public
    %% setter cannot restore its own undefined proxy default, so reject any
    %% unexpected mutation instead of silently using that proxy.
    {ok, Proxies} = httpc:get_options([proxy, https_proxy], Profile),
    true = lists:all(fun({_Key, Value}) -> Value =:= {undefined, []} end, Proxies),
    Profile.

guard(Caller, Reply, Deadline, Work) ->
    CallerMonitor = erlang:monitor(process, Caller),
    Owner = self(),
    {Worker, WorkerMonitor} = spawn_monitor(fun() ->
        Answer = sanitized(fun() -> Work(Owner) end),
        Owner ! {result, Answer}
    end),
    try
        Answer = await(Caller, CallerMonitor, Worker, WorkerMonitor, Deadline, undefined),
        Reply ! {Reply, Answer}
    after
        exit(Worker, kill),
        erlang:demonitor(CallerMonitor, [flush]),
        erlang:demonitor(WorkerMonitor, [flush])
    end.

await(Caller, CallerMonitor, Worker, WorkerMonitor, Deadline, Request) ->
    receive
        {request, Profile, RequestId} ->
            await(Caller, CallerMonitor, Worker, WorkerMonitor, Deadline, {Profile, RequestId});
        {result, Answer} -> Answer;
        {'DOWN', CallerMonitor, process, Caller, _} -> cancel(Request);
        {'DOWN', WorkerMonitor, process, Worker, _} -> cancel(Request);
        cancel -> cancel(Request)
    after max(0, Deadline - erlang:monotonic_time(millisecond)) -> cancel(Request)
    end.

%% Cancellation is documented but asynchronous. Inets may retain the handler
%% through a blocked connect/send until its own timeout. We measure this tail
%% instead of manipulating httpc's private processes to force immediate closure.
cancel(undefined) -> {error, unavailable};
cancel({Profile, RequestId}) ->
    _ = try httpc:cancel_request(RequestId, Profile) catch _:_ -> ok end,
    {error, unavailable}.

sanitized(Work) ->
    try Work() catch
        throw:response_too_large -> {error, response_too_large};
        throw:invalid_response -> {error, invalid_response};
        _:_ -> {error, unavailable}
    end.

perform(Owner, Client, Method, Path, Query, Auth, Body, Deadline) ->
    Request = prepare(Client, Method, Path, Query, Auth, Body),
    {ok, _} = application:ensure_all_started(ssl),
    Host = binary_to_list(maps:get(host, Client)),
    Trust = case maps:get(trust, Client) of
        system -> [{cacerts, public_key:cacerts_get()}];
        Options -> Options
    end,
    TLS = [{verify, verify_peer}, {server_name_indication, Host},
        {customize_hostname_check,
            [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]},
        {send_timeout, remaining(Deadline)}, {send_timeout_close, true} | Trust],
    Profile = profile(),
    HTTP = [{ssl, TLS}, {timeout, remaining(Deadline)},
        {connect_timeout, remaining(Deadline)}, {autoredirect, false},
        {autoretry, 0}, {relaxed, false}],
    {ok, RequestId} = httpc:request(Method, Request, HTTP,
        [{sync, false}, {full_result, true},
         %% A nonempty per-request socket_opts list tells OTP 28's manager to
         %% open a new close-after-use connection, without sharing trust state.
         {socket_opts, [{send_timeout, remaining(Deadline)}, {send_timeout_close, true}]}], Profile),
    Owner ! {request, Profile, RequestId},
    try
        receive
            {http, {RequestId, {{_Version, Status, _Reason}, _Headers, Bytes}}}
                    when is_integer(Status), is_binary(Bytes) ->
                decode(Status, Bytes, maps:get(max_body, Client), Deadline);
            {http, {RequestId, {error, _Reason}}} -> {error, unavailable}
        after remaining(Deadline) -> {error, unavailable}
        end
    after httpc:cancel_request(RequestId, Profile) end.

prepare(Client, Method, Path, Query, Auth, Body) ->
    true = lists:member(Method, [get, post, patch, put, delete]),
    true = is_binary(Path),
    true = printable(Path),
    {match, _} = re:run(Path, ~S"^/(auth|rest)/v1/[A-Za-z0-9_/-]+$"),
    Target = case Query of [] -> Path; _ -> iolist_to_binary([Path, $?, query(Query)]) end,
    Key = (maps:get(key, Client))(),
    Authorization = case Auth of
        anonymous -> true = public_key_type(Key), [];
        server -> false = public_key_type(Key), [];
        {user, Token} ->
            true = public_key_type(Key),
            true = printable(Token),
            [{"authorization", "Bearer " ++ binary_to_list(Token)}]
    end,
    Prefer = case {Path, Method} of
        {<<"/rest/v1/", _/binary>>, M} when M =:= post; M =:= patch; M =:= delete ->
            [{"prefer", "return=representation"}];
        _ -> []
    end,
    Headers = [{"connection", "close"}, {"accept", "application/json"},
        {"accept-encoding", "identity"}, {"apikey", binary_to_list(Key)}
        | Authorization ++ Prefer],
    Host = maps:get(host, Client),
    HostPart = case binary:match(Host, ~":") of
        nomatch -> Host;
        _ -> [~"[", Host, ~"]"]
    end,
    PortPart = case maps:get(port, Client) of
        443 -> <<>>;
        Port -> [$:, integer_to_binary(Port)]
    end,
    URL = binary_to_list(iolist_to_binary([~"https://", HostPart, PortPart, Target])),
    Payload = case Body of undefined -> <<>>; _ -> iolist_to_binary(json:encode(Body)) end,
    case Method of
        get ->
            %% httpc does not expose GET-with-body through its public API.
            true = Body =:= undefined,
            {URL, [{"content-type", "application/json"} | Headers]};
        _ -> {URL, Headers, "application/json", Payload}
    end.

public_key_type(<<"sb_publishable_", _/binary>>) -> true;
public_key_type(<<"sb_secret_", _/binary>>) -> false.

query(Pairs) ->
    true = lists:all(fun
        ({K, V}) when is_binary(K), is_binary(V) -> true;
        (_) -> false
    end, Pairs),
    lists:join($&, [[uri_string:quote(K), $=, uri_string:quote(V)] || {K, V} <- Pairs]).

remaining(Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        N when N > 0 -> N;
        _ -> throw(unavailable)
    end.

decode(Status, Bytes, Max, Deadline) ->
    _ = remaining(Deadline),
    case Status of
        N when N >= 300, N < 400 -> {error, unavailable};
        N when N < 200; N >= 600 -> throw(invalid_response);
        204 -> {ok, 204, null};
        _ ->
            case byte_size(Bytes) > Max of
                true -> throw(response_too_large);
                false -> ok
            end,
            case {Status >= 400, Bytes} of
                {true, _} -> {ok, Status, null};
                {false, <<>>} -> {ok, Status, null};
                {false, _} ->
                    Decoded = try json:decode(Bytes)
                        catch _:_ -> throw(invalid_response) end,
                    _ = remaining(Deadline),
                    {ok, Status, Decoded}
            end
    end.
