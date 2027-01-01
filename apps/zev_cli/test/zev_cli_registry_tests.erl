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

%% A wrong key, a page that is not an index, and a real signature mismatch
%% are three different repairs, so each is reported as what it is.
failures_are_told_apart_test() ->
    {Private, Public} = key(), {_, Other} = key(),
    #'RSAPrivateKey'{modulus = N, publicExponent = E} = Private,
    Pem = fun(Type, Key) -> public_key:pem_encode([public_key:pem_entry_encode(Type, Key)]) end,
    Body = signed(Private, ~"zev", [~"0.10.0"]),
    %% The published key is written this way, not as SubjectPublicKeyInfo.
    Pkcs1 = Pem('RSAPublicKey', #'RSAPublicKey'{modulus = N, publicExponent = E}),
    ?assertEqual([~"0.10.0"], zev_cli_registry:decode(Body, Pkcs1, ~"zev")),
    Page = ~"<html><body>Sign in to the guest network</body></html>",
    %% A field kind this reader does not know, inside a correctly signed index.
    Newer = iolist_to_binary([bytes(2, ~"zev"), bytes(3, ~"zev"), <<(9 bsl 3 bor 5), 1, 2, 3, 4>>]),
    Cases = [
        {"repo_public_key in rebar.config is malformed", Body, ~"not a key"},
        {"repo_public_key in rebar.config is malformed", Body, Pem('RSAPrivateKey', Private)},
        {"repo_public_key in rebar.config is malformed", Body, <<Public/binary, Public/binary>>},
        {"did not answer with a registry index", Page, Public},
        {"did not answer with a registry index", zlib:gzip(Page), Public},
        {"is not signed by repo_public_key", Body, Other},
        {"is not signed by repo_public_key", zlib:gzip([bytes(1, ~"changed"), bytes(2, ~"not a signature")]), Public},
        {"signed index of another package or repository", signed(Private, ~"other", [~"0.10.0"]), Public},
        {"this zev cannot read its contents", zlib:gzip([bytes(1, Newer), bytes(2, public_key:sign(Newer, sha512, Private))]), Public}],
    [begin
        Message = refusal(fun() -> zev_cli_registry:decode(Response, Key, ~"zev") end),
        ?assertNotEqual({Expected, nomatch}, {Expected, string:find(Message, Expected)}),
        %% Neither the key nor the response is repeated to the terminal.
        [?assertEqual(nomatch, string:find(Message, Leak)) || Leak <- ["-----", "Sign in", "html", "not a key"]]
    end || {Expected, Response, Key} <- Cases],
    %% The key is the app's own text, so it is reported without a request:
    %% this registry is a closed loopback port that cannot answer.
    Closed = [{hex, [{repos, [#{name => ~"zev", repo_url => ~"http://127.0.0.1:1/none", repo_public_key => ~"not a key"}]}]}],
    ?assertNotEqual(nomatch, string:find(refusal(fun() -> zev_cli_registry:tags(Closed, zev) end), "is malformed")).

refusal(Fun) -> try Fun() of _ -> error(accepted) catch throw:{cli_error, Message} -> Message end.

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

registry_command_test() ->
    {Private, Public} = key(),
    Body = signed(Private, ~"zev", [~"0.11.0", {retired, ~"0.11.2"}]),
    ?assertEqual([~"0.11.0"], zev_cli_registry:decode(Body, Public, ~"zev")),
    Response = [~"200 OK", crlf(), ~"Content-Length: ", integer_to_binary(byte_size(Body)), crlf(), crlf(), Body],
    {ok, Cwd} = file:get_cwd(),
    Root = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-registry-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Bundle = code:lib_dir(zev_cli),
    ok = file:make_dir(Root),
    try
        ok = file:set_cwd(Root),
        ok = file:write_file(".zev", ~"test_app\n"),
        [with_registry(Public, Response, fun([Hex]) ->
            Original = iolist_to_binary(["{deps,[{zev,{git_subdir,\"mirror\",{tag,\"v0.10.0\"},\"apps/zev\"}}]}.\n",
                io_lib:format("~p.~n", [Hex])]),
            ok = file:write_file("rebar.config", Original),
            Rebar = fun(_, ["upgrade", "zev"], []) -> Status; (_, ["eunit"], []) -> 0 end,
            Project = #{root => Root, build_root => Root},
            case Mode of
                dry -> ?assertEqual(0, zev_cli:run(["registry", "--dry-run"], Bundle));
                retired -> ?assertEqual(1, zev_cli:run(["registry", "0.11.2", "--dry-run"], Bundle));
                _ -> ?assertEqual(Status, zev_cli_move:run(Project, Bundle, #{}, Rebar))
            end,
            case Mode of
                apply ->
                    ?assertMatch({ok, #{deps := [#{url := registry, tag := "v0.11.0"}]}},
                        zev_cli_deps:inspect(Root));
                _ -> ?assertEqual({ok, Original}, file:read_file("rebar.config"))
            end
        end) || {Mode, Status} <- [{dry, 0}, {retired, 1}, {apply, 0}, {rollback, 1}]]
    after
        ok = file:set_cwd(Cwd),
        ok = file:del_dir_r(Root)
    end.

registry(Public, Response) ->
    with_registry(Public, Response, fun(Config) -> zev_cli_registry:tags(Config, zev) end).

with_registry(Public, Response, Fun) ->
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
    try Fun([{hex, [{repos, [Repo]}]}])
    after unlink(Server), exit(Server, kill), gen_tcp:close(Listen) end.

missing_repository_test() ->
    ?assertThrow({cli_error, _}, zev_cli_registry:tags([{deps, []}])).

key() ->
    Private = public_key:generate_key({rsa, 2048, 65537}),
    #'RSAPrivateKey'{modulus = N, publicExponent = E} = Private,
    Entry = public_key:pem_entry_encode('SubjectPublicKeyInfo', #'RSAPublicKey'{modulus = N, publicExponent = E}),
    {Private, public_key:pem_encode([Entry])}.

signed(Private, Name, Versions) ->
    Payload = iolist_to_binary([[bytes(1, release(V)) || V <- Versions], bytes(2, Name), bytes(3, ~"zev")]),
    zlib:gzip([bytes(1, Payload), bytes(2, public_key:sign(Payload, sha512, Private))]).

release({retired, V}) -> [bytes(1, V), bytes(4, [8, 1])];
release(V) -> bytes(1, V).

bytes(Number, Data) ->
    Value = iolist_to_binary(Data),
    [Number bsl 3 bor 2, varint(byte_size(Value)), Value].
varint(N) when N < 128 -> N;
varint(N) -> [N band 127 bor 128 | [varint(N bsr 7)]].
