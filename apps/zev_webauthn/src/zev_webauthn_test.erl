-module(zev_webauthn_test).
-moduledoc """
A simulated passkey device for tests. It makes real keys and real signatures in
the shapes a browser sends, so `zev_webauthn` and your sign-in routes are
exercised against genuine cryptography without a browser.

```erlang
Expected = #{origin => ~"https://app.test", challenge => zev_webauthn:challenge()},
Device = zev_webauthn_test:new(es256),
{ok, Passkey} = zev_webauthn:register(zev_webauthn_test:create(Device, Expected, #{}), Expected),
{ok, _} = zev_webauthn:authenticate(zev_webauthn_test:get(Device, Expected, #{}), Passkey, Expected).
```

The last argument of `create/3` and `get/3` makes the device lie in one
specific way, to test a refusal. All keys are optional:

- `client => Map`: merged over the client data, for example
  `#{challenge => Other}`, `#{origin => Other}` or `#{type => Other}`.
- `site => Host`: bind the answer to another host name.
- `flags => Integer`: authenticator flags; `16#01` is presence without
  verification.
- `count => Integer` (`get/3`): the signature counter to report.
- `signed => Binary` (`get/3`): sign these bytes instead of the real ones.
- `raw_id => Binary`, `cose => Map`, `extensions => Binary` (`create/3`):
  a mismatched ID, another public key, or trailing bytes.

Test use only: private keys live in the returned map.
""".
-compile(warn_missing_doc).
-export([new/1, create/3, get/3]).
-export_type([device/0]).

-doc "A device holding one key. Opaque; pass it to `create/3` and `get/3`.".
-type device() :: map().

-doc "A new device with one key of the given kind.".
-spec new(es256 | eddsa | rs256) -> device().
new(Algorithm) ->
    Id = crypto:strong_rand_bytes(16),
    {Cose, Sign} = case Algorithm of
        es256 ->
            {<<4, X:32/binary, Y:32/binary>>, Private} = crypto:generate_key(ecdh, secp256r1),
            {#{1 => 2, 3 => -7, -1 => 1, -2 => X, -3 => Y},
                fun(Message) -> crypto:sign(ecdsa, sha256, Message, [Private, secp256r1]) end};
        eddsa ->
            {Public, Private} = crypto:generate_key(eddsa, ed25519),
            {#{1 => 1, 3 => -8, -1 => 6, -2 => Public},
                fun(Message) -> crypto:sign(eddsa, none, Message, [Private, ed25519]) end};
        rs256 ->
            {[E, N], Private} = crypto:generate_key(rsa, {2048, 65537}),
            {#{1 => 3, 3 => -257, -1 => N, -2 => E},
                fun(Message) -> crypto:sign(rsa, sha256, Message, Private) end}
    end,
    #{id => Id, cose => Cose, sign => Sign, count => 0}.

-doc "The device's answer to a registration: the JSON text `zev_webauthn:register/2` takes.".
-spec create(device(), zev_webauthn:expected(), map()) -> binary().
create(#{id := Id, cose := Cose, count := Count}, #{origin := Origin, challenge := Challenge}, Lies) ->
    Flags = maps:get(flags, Lies, 16#45),
    Attested = <<0:128, (byte_size(Id)):16, Id/binary, (iolist_to_binary(cbor(maps:get(cose, Lies, Cose))))/binary,
        (maps:get(extensions, Lies, <<>>))/binary>>,
    AuthData = <<(site(Origin, Lies))/binary, Flags:8, Count:32, Attested/binary>>,
    Attestation = iolist_to_binary(cbor(#{~"fmt" => ~"none", ~"attStmt" => #{}, ~"authData" => AuthData})),
    iolist_to_binary(json:encode(#{
        id => b64(Id), rawId => b64(maps:get(raw_id, Lies, Id)), type => ~"public-key",
        response => #{clientDataJSON => b64(client(~"webauthn.create", Origin, Challenge, Lies)),
            attestationObject => b64(Attestation)}})).

-doc "The device's answer to a sign-in: the JSON text `zev_webauthn:authenticate/3` takes.".
-spec get(device(), zev_webauthn:expected(), map()) -> binary().
get(#{id := Id, sign := Sign} = Device, #{origin := Origin, challenge := Challenge}, Lies) ->
    Count = maps:get(count, Lies, maps:get(count, Device)),
    AuthData = <<(site(Origin, Lies))/binary, (maps:get(flags, Lies, 16#05)):8, Count:32>>,
    Client = client(~"webauthn.get", Origin, Challenge, Lies),
    Signature = Sign(<<(maps:get(signed, Lies, AuthData))/binary, (crypto:hash(sha256, Client))/binary>>),
    iolist_to_binary(json:encode(#{
        id => b64(Id), rawId => b64(Id), type => ~"public-key",
        response => #{clientDataJSON => b64(Client), authenticatorData => b64(AuthData),
            signature => b64(Signature), userHandle => b64(~"user")}})).

client(Type, Origin, Challenge, Lies) ->
    iolist_to_binary(json:encode(maps:merge(
        #{type => Type, challenge => Challenge, origin => Origin, crossOrigin => false},
        maps:get(client, Lies, #{})))).

site(Origin, Lies) ->
    crypto:hash(sha256, maps:get(site, Lies, maps:get(host, uri_string:parse(Origin)))).

b64(Bytes) -> base64:encode(Bytes, #{mode => urlsafe, padding => false}).

%% Just enough CBOR encoding for the shapes above.
cbor(N) when is_integer(N), N >= 0 -> head(0, N);
cbor(N) when is_integer(N) -> head(1, -1 - N);
cbor(Map) when is_map(Map) ->
    [head(5, map_size(Map)) | [[cbor(K), cbor(V)] || K := V <- Map]];
cbor(Text) when is_binary(Text) ->
    %% Text for labels, bytes for everything binary.
    case lists:member(Text, [~"fmt", ~"attStmt", ~"authData", ~"none"]) of
        true -> [head(3, byte_size(Text)), Text];
        false -> [head(2, byte_size(Text)), Text]
    end.

head(Major, N) when N < 24 -> <<Major:3, N:5>>;
head(Major, N) when N < 256 -> <<Major:3, 24:5, N:8>>;
head(Major, N) when N < 65536 -> <<Major:3, 25:5, N:16>>;
head(Major, N) -> <<Major:3, 26:5, N:32>>.
