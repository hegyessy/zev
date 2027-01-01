-module(zev_cli_registry_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("public_key/include/public_key.hrl").

published_versions_test() ->
    {Private, Public} = key(),
    Body = signed(Private, ~"zev", [~"0.10.0", ~"0.11.0-rc.1"]),
    ?assertEqual([~"0.10.0", ~"0.11.0-rc.1"], zev_cli_registry:decode(Body, Public, ~"zev")).

untrusted_responses_test() ->
    {Private, Public} = key(), {_, Other} = key(),
    Body = signed(Private, ~"zev", [~"0.10.0"]),
    try zev_cli_registry:decode(Body, Other, ~"zev") of
        _ -> error(accepted)
    catch throw:{cli_error, Message} -> ?assert(string:find(Message, "not signed") =/= nomatch)
    end,
    [?assertThrow({cli_error, _}, zev_cli_registry:decode(B, K, ~"zev")) || {B, K} <- [
        {Body, Other}, {Body, ~"not a key"}, {~"<html>", Public},
        {signed(Private, ~"other", [~"0.10.0"]), Public}]].

response_limits_test() ->
    {Private, Public} = key(),
    TooLarge = fun(Body) ->
        try zev_cli_registry:decode(Body, Public, ~"zev") of
            _ -> error(accepted)
        catch throw:{cli_error, Message} ->
            ?assert(string:find(Message, "too large") =/= nomatch)
        end
    end,
    TooLarge(binary:copy(<<0>>, 2 * 1024 * 1024 + 1)),
    TooLarge(zlib:gzip(binary:copy(<<0>>, 8 * 1024 * 1024 + 1))),
    %% An overlong length that would otherwise decode to a valid signed package.
    Payload = iolist_to_binary([bytes(2, ~"zev"), bytes(3, ~"zev")]),
    Signature = public_key:sign(Payload, sha512, Private),
    Rest = bytes(2, Signature),
    [begin
        Body = zlib:gzip([10, Length, Payload, Rest]),
        ?assertThrow({cli_error, _}, zev_cli_registry:decode(Body, Public, ~"zev"))
    end || Length <- [[138, lists:duplicate(9, 128), 0], [138, lists:duplicate(8, 128), 2]]],
    Valid = zlib:gzip([Rest, bytes(1, Payload)]),
    ?assertEqual([], zev_cli_registry:decode(Valid, Public, ~"zev")),
    ?assertThrow({cli_error, _}, zev_cli_registry:decode(binary:part(Valid, 0, byte_size(Valid)-1), Public, ~"zev")).

registry_transport_test() ->
    {Private, Public} = key(),
    Body = signed(Private, ~"zev", [~"0.11.0"]),
    ?assertEqual(["v0.11.0"], registry(Public, [~"200 OK", crlf(), ~"Content-Length: ",
        integer_to_binary(byte_size(Body)), crlf(), crlf(), Body])),
    ?assertEqual(["v0.11.0"], registry(Public, [~"200 OK", crlf(), ~"Connection: close", crlf(), crlf(), Body])),
    ?assertEqual([], registry(Public, [~"404 Missing", crlf(), ~"Content-Length: 0", crlf(), crlf()])),
    Chunked = [~"200 OK", crlf(), ~"Transfer-Encoding: chunked", crlf(), crlf(),
        integer_to_binary(byte_size(Body), 16), crlf(), Body, crlf(), ~"0", crlf(), crlf()],
    ?assertEqual(["v0.11.0"], registry(Public, Chunked)),
    ?assertEqual(["v0.11.0"], registry(Public, {redirect, Chunked})),
    Large = binary:copy(<<0>>, 2097153),
    check_large(Public, [~"200 OK", crlf(), ~"Content-Length: 2097153", crlf(), crlf(), Large]),
    lists:foreach(fun(Header) ->
        try registry(Public, [~"500 Error", crlf(), Header, crlf(), crlf(), Large]) of
            _ -> error(accepted)
        catch throw:{cli_error, Message} ->
            ?assert(string:find(Message, "answered 500") =/= nomatch),
            ?assert(length(Message) < 120)
        end
    end, [~"Content-Length: 2097153", ~"Connection: close"]),
    check_large(Public, [~"200 OK", crlf(), ~"Transfer-Encoding: chunked", crlf(), crlf(), ~"200001", crlf()]),
    check_large(Public, [~"200 OK", crlf(), ~"Connection: close", crlf(), crlf(), Large]).

check_large(Public, Response) ->
    try registry(Public, Response) of
        _ -> error(accepted)
    catch throw:{cli_error, Message} -> ?assert(string:find(Message, "too large") =/= nomatch)
    end.

crlf() -> <<13, 10>>.

registry(Public, Response) ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {ip, {127,0,0,1}}, {active, false}]),
    {ok, Port} = inet:port(Listen),
    Server = spawn_link(fun() ->
        case Response of
            {redirect, _} ->
                {ok, First} = gen_tcp:accept(Listen, 3000),
                {ok, _} = gen_tcp:recv(First, 0, 3000),
                ok = gen_tcp:send(First, [~"HTTP/1.1 302 Found", crlf(), ~"Location: /current", crlf(), crlf()]),
                gen_tcp:close(First);
            _ -> ok
        end,
        {ok, Client} = gen_tcp:accept(Listen, 3000),
        {ok, _} = gen_tcp:recv(Client, 0, 3000),
        Reply = case Response of {redirect, Target} -> Target; _ -> Response end,
        _ = gen_tcp:send(Client, [~"HTTP/1.1 ", Reply]),
        gen_tcp:close(Client)
    end),
    Url = iolist_to_binary([~"http://127.0.0.1:", integer_to_binary(Port)]),
    Repo = #{name => ~"zev", repo_url => Url, repo_public_key => Public},
    try zev_cli_registry:tags([{hex, [{repos, [Repo]}]}], zev)
    after unlink(Server), exit(Server, kill), gen_tcp:close(Listen) end.

missing_repository_test() ->
    ?assertThrow({cli_error, _}, zev_cli_registry:tags([{deps, []}])).

key() ->
    Private = public_key:generate_key({rsa, 2048, 65537}),
    #'RSAPrivateKey'{modulus = N, publicExponent = E} = Private,
    Entry = public_key:pem_entry_encode('SubjectPublicKeyInfo', #'RSAPublicKey'{modulus = N, publicExponent = E}),
    {Private, public_key:pem_encode([Entry])}.

signed(Private, Name, Versions) ->
    Payload = iolist_to_binary([[bytes(1, bytes(1, V)) || V <- Versions], bytes(2, Name), bytes(3, ~"zev")]),
    zlib:gzip([bytes(1, Payload), bytes(2, public_key:sign(Payload, sha512, Private))]).

bytes(Number, Data) ->
    Value = iolist_to_binary(Data),
    [Number bsl 3 bor 2, varint(byte_size(Value)), Value].
varint(N) when N < 128 -> N;
varint(N) -> [N band 127 bor 128 | [varint(N bsr 7)]].
