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
    [?assertThrow({cli_error, _}, zev_cli_registry:decode(B, K, ~"zev")) || {B, K} <- [
        {Body, Other}, {Body, ~"not a key"}, {~"<html>", Public},
        {signed(Private, ~"other", [~"0.10.0"]), Public}]].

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
