-module(zev_surrealdb).
-moduledoc """
Single JSON documents in a dedicated, schemaless SurrealDB 4 table.

Use a database user with full read and write access to that table. Reserve
the table for this client. Every create and replacement writes a fresh
opaque revision. Keep it with the draft you edit. A missing record or
changed revision makes a replacement or deletion conflict.

IDs are nonempty UTF-8 binaries up to 512 bytes. Data is a map with UTF-8
binary keys. Values may be UTF-8 binaries, integers in the range
−9007199254740991 to 9007199254740991, floats, true, false, null, maps
and lists of these values. The server can return whole floats as integers.
Use at most 32 nested containers. Table names, IDs, revisions and data
travel as bound RPC variables.

Operations use a fresh connection and a single request. No redirects or
retries. The RPC endpoint must send a Content-Length header and an
uncompressed response. A timeout or malformed response can follow a committed write.
Read the document and reconcile changes before deciding how to proceed.
There are no joins, migrations or multi-document transactions in this API.
""".
-compile(warn_missing_doc).
-export([new/1, get/2, create/3, replace/4, delete/3]).
-export_type([client/0, document/0, failure/0]).

-doc "Reusable server-side connection settings. Keep this value private.".
-opaque client() :: map().
-doc "Data as returned by SurrealDB, with the revision needed for edits.".
-type document() :: #{data := map(), revision := binary()}.
-doc """
An invalid argument, oversized request, conflicting write or unavailable
service. Unavailable includes authorization errors, oversized or malformed
responses and database failures. The client discards server diagnostics.
""".
-type failure() :: {error, invalid | too_large | conflict | unavailable}.

-doc """
Build a client without opening a connection. Required binary settings are
`url` (HTTPS origin only), `namespace`, `database`, `table`, `username`
and `password`. Names use letters, digits and underscores. Basic credentials
must be printable ASCII. Use `development_http => true` only for a disposable
`http://127.0.0.1:PORT` instance. HTTPS verifies the hostname and system CAs.
Use `cacerts` to supply a list of DER-encoded trusted CA certificates instead.

`timeout` defaults to 5000 milliseconds per request. `max_body` defaults
to 1048576 bytes for each encoded RPC request and response. Invalid settings
raise `{invalid_option, surrealdb, Key, Reason}` without their value.
""".
-spec new(map()) -> client().
new(Options) when is_map(Options) ->
    Allowed = [url, namespace, database, table, username, password,
        timeout, max_body, development_http, cacerts],
    check(maps:without(Allowed, Options) =:= #{}, options, unknown_keys),
    Development = maps:get(development_http, Options, false),
    check(is_boolean(Development), development_http, expected_boolean),
    Origin = origin(required(url, Options), Development),
    User = credential(username, Options),
    check(binary:match(User, ~":") =:= nomatch, username, unexpected_colon),
    Password = credential(password, Options),
    Basic = base64:encode(<<User/binary, $:, Password/binary>>),
    Origin#{namespace => name(namespace, Options), database => name(database, Options),
        table => name(table, Options), authorization => fun() -> Basic end,
        timeout => limit(timeout, Options, 5000), max_body => limit(max_body, Options, 1048576),
        trust => trust(Options)};
new(_) -> invalid(options, expected_map).

required(Key, Options) ->
    case maps:find(Key, Options) of
        {ok, Value} -> Value;
        error -> invalid(Key, required)
    end.

check(true, _, _) -> ok;
check(false, Key, Reason) -> invalid(Key, Reason).
invalid(Key, Reason) -> error({invalid_option, surrealdb, Key, Reason}, []).

origin(URL, Development) ->
    try
        true = is_binary(URL),
        #{scheme := Scheme, host := Host, path := Path} = URI = uri_string:parse(URL),
        true = maps:without([scheme, host, port, path], URI) =:= #{},
        true = Path =:= <<>> orelse Path =:= ~"/",
        match = re:run(Host, ~S"^[A-Za-z0-9.-]+\z", [{capture, none}]),
        Port = maps:get(port, URI, 443),
        true = is_integer(Port) andalso Port > 0 andalso Port =< 65535,
        Transport = case {Scheme, Host, Development} of
            {~"https", _, _} -> ssl;
            {~"http", ~"127.0.0.1", true} when is_map_key(port, URI) -> gen_tcp
        end,
        #{host => Host, port => Port, transport => Transport}
    catch _:_ -> invalid(url, expected_https_or_development_origin) end.

trust(#{cacerts := Certs}) ->
    Valid = try Certs =/= [] andalso lists:all(fun is_binary/1, Certs)
        catch _:_ -> false end,
    check(Valid, cacerts, expected_der_certificates),
    {cacerts, Certs};
trust(_) -> system.

name(Key, Options) ->
    Value = required(Key, Options),
    check(is_binary(Value) andalso
        re:run(Value, ~S"^[A-Za-z0-9_]{1,128}\z", [{capture, none}]) =:= match,
        Key, expected_name),
    Value.

credential(Key, Options) ->
    Value = required(Key, Options),
    check(is_binary(Value) andalso
        re:run(Value, ~S"^[ -~]+\z", [{capture, none}]) =:= match, Key, expected_printable),
    Value.

limit(Key, Options, Default) ->
    Value = maps:get(Key, Options, Default),
    check(is_integer(Value) andalso Value > 0 andalso Value < 1 bsl 32,
        Key, expected_positive_integer),
    Value.

-doc "Read the current document. Only a successful empty selection returns `not_found`.".
-spec get(client(), binary()) -> {ok, document()} | not_found | failure().
get(Client, Id) -> query(Client, Id, get, #{}).

-doc "Insert one document with a fresh revision. An existing ID returns `{error, conflict}`.".
-spec create(client(), binary(), map()) -> {ok, document()} | failure().
create(Client, Id, Data) -> write(Client, Id, create, Data, #{}).

-doc "Replace all data if the stored revision still matches. Returns the new document or a failure.".
-spec replace(client(), binary(), binary(), map()) -> {ok, document()} | failure().
replace(Client, Id, Revision, Data) ->
    write(Client, Id, replace, Data, #{expected => Revision}).

-doc "Delete only the matching revision. A missing or changed document returns `{error, conflict}`.".
-spec delete(client(), binary(), binary()) -> ok | failure().
delete(Client, Id, Revision) -> query(Client, Id, delete, #{expected => Revision}).

write(Client, Id, Action, Data, Params) ->
    case is_map(Data) andalso value(Data, 32) of
        true ->
            Revision = binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
            query(Client, Id, Action, Params#{data => Data, revision => Revision});
        false -> {error, invalid}
    end.

value(Bin, _) when is_binary(Bin) -> text(Bin);
value(N, _) when is_integer(N) -> abs(N) =< 9007199254740991;
value(N, _) when is_float(N); is_boolean(N); N =:= null -> true;
value(Map, Depth) when is_map(Map), Depth > 0 ->
    maps:fold(fun(K, V, Valid) ->
        Valid andalso text(K) andalso value(V, Depth - 1)
    end, true, Map);
value(List, Depth) when is_list(List), Depth > 0 -> elements(List, Depth - 1);
value(_, _) -> false.

elements([], _) -> true;
elements([Head | Tail], Depth) -> value(Head, Depth) andalso elements(Tail, Depth);
elements(_, _) -> false.

text(Bin) -> is_binary(Bin) andalso unicode:characters_to_binary(Bin) =:= Bin.

revision(Bin) ->
    is_binary(Bin) andalso re:run(Bin, ~S"^[a-f0-9]{32}\z", [{capture, none}]) =:= match.

query(#{table := Table} = Client, Id, Action, Params) ->
    Valid = is_binary(Id) andalso byte_size(Id) > 0 andalso byte_size(Id) =< 512
        andalso text(Id) andalso (not is_map_key(expected, Params)
            orelse revision(maps:get(expected, Params))),
    case Valid of
        false -> {error, invalid};
        true ->
            try
                Body = json:encode(#{id => 1, method => ~"query",
                    params => [statement(Action), Params#{tb => Table, key => Id}]}),
                case iolist_size(Body) =< maps:get(max_body, Client) of
                    false -> {error, too_large};
                    true ->
                        #{~"id" := 1, ~"result" := [Reply]} = Envelope = rpc(Client, Body),
                        false = is_map_key(~"error", Envelope),
                        result(Action, Params, Reply)
                end
            catch _:_ -> {error, unavailable} end
    end;
query(_, _, _, _) -> {error, invalid}.

statement(get) ->
    ~"SELECT data, revision FROM type::record($tb, $key)";
statement(create) ->
    ~"CREATE type::record($tb, $key) SET data = $data, revision = $revision RETURN data, revision";
statement(replace) ->
    ~"""
    UPDATE type::record($tb, $key) SET data = $data, revision = $revision
    WHERE revision = $expected RETURN data, revision
    """;
statement(delete) ->
    ~"DELETE type::record($tb, $key) WHERE revision = $expected RETURN BEFORE".

result(create, _, #{~"status" := ~"ERR", ~"kind" := ~"AlreadyExists",
        ~"details" := #{~"kind" := ~"Record"}}) ->
    {error, conflict};
result(get, _, #{~"status" := ~"OK", ~"result" := []}) -> not_found;
result(Action, _, #{~"status" := ~"OK", ~"result" := []})
        when Action =:= replace; Action =:= delete ->
    {error, conflict};
result(delete, #{expected := Rev}, #{~"status" := ~"OK", ~"result" := [#{~"revision" := Rev}]}) ->
    ok;
result(Action, Params, #{~"status" := ~"OK",
        ~"result" := [#{~"data" := Data, ~"revision" := Rev}]}) when Action =/= delete ->
    true = is_map(Data) andalso value(Data, 32) andalso revision(Rev),
    Rev = maps:get(revision, Params, Rev),
    {ok, #{data => Data, revision => Rev}};
result(_, _, _) -> {error, unavailable}.

%% A single, bounded HTTP/1.1 exchange. The direct RPC endpoint sends
%% Content-Length. Reject other framing, including responses from redirects.
rpc(#{transport := Transport, host := Host, port := Port, authorization := Auth,
        namespace := NS, database := DB, timeout := Timeout, max_body := Limit} = Client, Body) ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    Request = [~"POST /rpc HTTP/1.1\r\nHost: ", Host, $:, integer_to_binary(Port),
        ~"\r\nConnection: close\r\nAccept: application/json\r\nContent-Type: application/json",
        ~"\r\nSurreal-NS: ", NS, ~"\r\nSurreal-DB: ", DB,
        ~"\r\nSurreal-Auth-NS: ", NS, ~"\r\nSurreal-Auth-DB: ", DB,
        ~"\r\nAuthorization: Basic ", Auth(),
        ~"\r\nContent-Length: ", integer_to_binary(iolist_size(Body)), ~"\r\n\r\n", Body],
    Options = [binary, {active, false}, {packet, http_bin}, {packet_size, 8192},
        {send_timeout_close, true}],
    {ok, Socket} = connect(Client, Options, Deadline),
    SocketOpts = case Transport of gen_tcp -> inet; ssl -> ssl end,
    try
        ok = SocketOpts:setopts(Socket, [{send_timeout, remaining(Deadline)}]),
        ok = Transport:send(Socket, Request),
        Recv = fun() -> Transport:recv(Socket, 0, remaining(Deadline)) end,
        {ok, {http_response, _, 200, _}} = Recv(),
        Length = headers(Recv, 64, undefined),
        true = is_integer(Length) andalso Length > 0 andalso Length =< Limit,
        ok = SocketOpts:setopts(Socket, [{packet, raw}]),
        {ok, Bytes} = Transport:recv(Socket, Length, remaining(Deadline)),
        Reply = json:decode(Bytes),
        _ = remaining(Deadline),
        Reply
    after
        case Transport of gen_tcp -> gen_tcp:close(Socket); ssl -> ssl:close(Socket, 0) end
    end.

connect(#{transport := gen_tcp, port := Port}, Options, Deadline) ->
    gen_tcp:connect({127,0,0,1}, Port, Options, remaining(Deadline));
connect(#{transport := ssl, host := Host, port := Port, trust := Trust}, Options, Deadline) ->
    {ok, _} = application:ensure_all_started(ssl),
    Certs = case Trust of system -> {cacerts, public_key:cacerts_get()}; _ -> Trust end,
    TLS = [{verify, verify_peer}, Certs,
        {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}],
    ssl:connect(binary_to_list(Host), Port, TLS ++ Options, remaining(Deadline)).

headers(Recv, Budget, Length) when Budget > 0 ->
    case Recv() of
        {ok, http_eoh} -> Length;
        {ok, {http_header, _, 'Content-Length', _, N}} when Length =:= undefined ->
            match = re:run(N, ~S"^[0-9]{1,10}\z", [{capture, none}]),
            headers(Recv, Budget - 1, binary_to_integer(N));
        {ok, {http_header, _, Name, _, _}}
                when Name =/= 'Content-Length', Name =/= 'Transfer-Encoding' ->
            headers(Recv, Budget - 1, Length)
    end.

remaining(Deadline) ->
    N = Deadline - erlang:monotonic_time(millisecond),
    true = N > 0,
    N.
