-module(zev_webauthn).
-moduledoc """
Experimental passkey (WebAuthn) checks: what to ask the browser for, and whether
what it sends back is genuine. Pure functions: nothing here reads a request, a
session or a database. For the browser side in a Ze'ev application, see
`zev_passkey`.

**Experimental.** The checks are written by hand and have not yet been reviewed
by someone with WebAuthn experience. Read this module before relying on it for
anything valuable.

Malformed server options and incomplete stored passkey records raise
`{invalid_option, webauthn, Key, Reason}` without including their values.
A bad browser answer still returns `{error, Reason}`. Use a pathless HTTPS
origin or HTTP localhost and a challenge from `challenge/0`.

A ceremony has two halves. The server makes a random `challenge/0`, keeps it,
and renders `creation_options/1` (new passkey) or `request_options/1` (sign in)
into the page. The browser's answer comes back as the JSON text of
`credential.toJSON()` and goes to `register/2` or `authenticate/3` together
with the kept challenge and the site's origin.

What is checked, following the WebAuthn Level 3 verification steps:

- the answer is for this ceremony type, this challenge and this origin;
- the authenticator data is bound to this site (`rpIdHash`); the site is the
  origin's host name;
- the person was present and verified (PIN, fingerprint, face);
- backup state requires backup eligibility. Registration reports both flags.
  `backed_up` is a registration-time snapshot. Keep `backup_eligible` to
  check it on subsequent sign-ins. Omit the field for legacy records;
- the encoded COSE key is at most 2048 bytes. P-256 points must be on the
  curve. RSA uses a 2048 to 8192 bit odd modulus and an odd public exponent
  from 3 through 2^32 - 1. Ed25519 keys must be 32 bytes;
- for sign-in, the signature matches the stored public key, and the signature
  counter has not gone backwards.

These choices are fixed, not options: user verification is required, the
passkey is discoverable (it signs in without a user name), and public keys may
be ES256 (P-256), EdDSA (Ed25519) or RS256. Attestation is requested as `none`
and the attestation statement is not examined: the application learns that a
key exists, not which make of device holds it.

Signature counters: passkeys synced between devices (iCloud Keychain, Google
Password Manager) report 0 forever, so 0 after a stored 0 is accepted. Any
other counter must be greater than the stored one; otherwise the key may have
been copied and the result is `{error, counter}`.

Every input is untrusted. A malformed answer returns `{error, invalid}`; it
never raises. The CBOR decoder reads only what authenticators emit: integers,
byte and text strings, arrays, maps, tags and the simple values. Each decoded
object permits up to 16 nested arrays, maps or tags along a path.

Test with `zev_webauthn_test`, a simulated device.
""".
-compile(warn_missing_doc).
-export([challenge/0, creation_options/1, request_options/1, register/2, credential_id/1, authenticate/3]).

-export_type([expected/0, passkey/0, reason/0]).
-doc "What the server kept for this ceremony: the site's origin and the challenge it issued.".
-type expected() :: #{origin := binary(), challenge := binary()}.
-doc "What to store for a registered passkey. All three values are needed to sign in.".
-type passkey() :: #{id := binary(), public_key := binary(), sign_count := non_neg_integer(),
                     backup_eligible => boolean(), backed_up => boolean()}.
-doc """
Why an answer was refused: `invalid` (malformed), `type` (the other kind of
ceremony), `challenge`, `origin`, `site` (bound to another host), `not_verified`
(no PIN, fingerprint or face), `algorithm` (unsupported key), `signature`, or
`counter` (went backwards).
""".
-type reason() :: invalid | type | challenge | origin | site | not_verified | algorithm | signature | counter.

-define(UP, 16#01).
-define(UV, 16#04).
-define(BE, 16#08).
-define(BS, 16#10).
-define(MAX_KEY_BYTES, 2048).
-define(AT, 16#40).

%% ---------------------------------------------------------------------------
%% Asking

-doc "A fresh single-use challenge: 32 random bytes as unpadded base64url text.".
-spec challenge() -> binary().
challenge() -> encode(crypto:strong_rand_bytes(32)).

-doc """
Options for `navigator.credentials.create`, as a map ready for `json:encode/1`.

`user` is `#{id, name}`: `id` is the account's own ID (at most 64 bytes, no
personal information) and `name` is what the passkey picker will show. Asks
for a discoverable credential with user verification, so the passkey alone
signs the person in. `exclude` lists passkey IDs the account already has, so
the same device is not registered twice.
""".
-spec creation_options(#{origin := binary(), challenge := binary(), site := binary(),
    user := #{id := binary(), name := binary()}, exclude => [binary()]}) -> map().
creation_options(Options) ->
    {Origin, Challenge} = expected(Options),
    Site = required(site, Options),
    User = required(user, Options),
    require(is_map(User), user, expected_map),
    Id = required(id, User),
    Name = required(name, User),
    require(is_binary(Id) andalso byte_size(Id) >= 1 andalso byte_size(Id) =< 64,
        id, expected_1_to_64_bytes),
    require(text(Name), name, expected_nonempty_text),
    require(text(Site), site, expected_nonempty_text),
    Exclude = maps:get(exclude, Options, []),
    require(is_list(Exclude) andalso lists:all(fun text/1, Exclude), exclude, expected_id_list),
    #{rp => #{id => host(Origin), name => Site},
      user => #{id => encode(Id), name => Name, displayName => Name},
      challenge => Challenge,
      pubKeyCredParams => [#{type => ~"public-key", alg => Alg} || Alg <- [-7, -8, -257]],
      timeout => 300000,
      attestation => ~"none",
      excludeCredentials => [#{type => ~"public-key", id => Known} || Known <- Exclude],
      authenticatorSelection => #{residentKey => ~"required", userVerification => ~"required"}}.

-doc "Options for `navigator.credentials.get`: any passkey this person has for the site.".
-spec request_options(expected()) -> map().
request_options(Options) ->
    {Origin, Challenge} = expected(Options),
    #{rpId => host(Origin), challenge => Challenge, timeout => 300000,
      userVerification => ~"required", allowCredentials => []}.

%% ---------------------------------------------------------------------------
%% Checking

-doc "Checks the answer to `creation_options/1` and returns the passkey to store.".
-spec register(binary(), expected()) -> {ok, passkey()} | {error, reason()}.
register(Json, Expected) ->
    _ = expected(Expected),
    safely(fun() ->
        #{~"rawId" := RawId, ~"type" := ~"public-key",
          ~"response" := #{~"clientDataJSON" := ClientData, ~"attestationObject" := Attestation}} = json:decode(Json),
        ok = client_data(decode(ClientData), ~"webauthn.create", Expected),
        {#{~"authData" := AuthData}, <<>>} = cbor(decode(Attestation)),
        {Flags, Count, Attested} = authenticator_data(AuthData, Expected),
        Flags band ?AT =/= 0 orelse throw(invalid),
        <<_Aaguid:16/binary, Length:16, Id:Length/binary, KeyAndExtensions/binary>> = Attested,
        Id =:= decode(RawId) andalso Length > 0 andalso Length =< 1023 orelse throw(invalid),
        {Cose, After} = cbor(KeyAndExtensions),
        Size = byte_size(KeyAndExtensions) - byte_size(After),
        Size =< ?MAX_KEY_BYTES orelse throw(algorithm),
        _ = key(Cose),
        Key = binary:part(KeyAndExtensions, 0, Size),
        {ok, #{id => encode(Id), public_key => encode(Key), sign_count => Count,
               backup_eligible => Flags band ?BE =/= 0, backed_up => Flags band ?BS =/= 0}}
    end).

-doc """
The passkey ID named in a sign-in answer, for looking up the stored passkey
before `authenticate/3`. Proves nothing by itself.
""".
-spec credential_id(binary()) -> {ok, binary()} | {error, invalid}.
credential_id(Json) ->
    safely(fun() ->
        #{~"rawId" := RawId} = json:decode(Json),
        {ok, encode(decode(RawId))}
    end).

-doc """
Checks the answer to `request_options/1` against the stored passkey and returns
the signature counter to store. A counter that fails to advance, on a passkey
that uses one, means the key may have been copied and returns `{error, counter}`.
""".
-spec authenticate(binary(), passkey(), expected()) -> {ok, non_neg_integer()} | {error, reason()}.
authenticate(Json, Passkey, Expected) ->
    _ = expected(Expected),
    require(is_map(Passkey), passkey, expected_map),
    Id = required(id, Passkey),
    Key = required(public_key, Passkey),
    Stored = required(sign_count, Passkey),
    require(is_binary(Id) andalso Id =/= <<>>, id, expected_binary),
    require(is_binary(Key) andalso Key =/= <<>>, public_key, expected_binary),
    require(is_integer(Stored) andalso Stored >= 0, sign_count, expected_nonnegative_integer),
    safely(fun() ->
        #{~"rawId" := RawId, ~"type" := ~"public-key",
          ~"response" := #{~"clientDataJSON" := ClientData, ~"authenticatorData" := Data64,
              ~"signature" := Signature}} = json:decode(Json),
        decode(RawId) =:= decode(Id) orelse throw(invalid),
        ClientBytes = decode(ClientData),
        ok = client_data(ClientBytes, ~"webauthn.get", Expected),
        AuthData = decode(Data64),
        {Flags, Count, _} = authenticator_data(AuthData, Expected),
        Eligible = Flags band ?BE =/= 0,
        Eligible = maps:get(backup_eligible, Passkey, Eligible),
        byte_size(Key) =< 4 * ((?MAX_KEY_BYTES + 2) div 3) orelse throw(algorithm),
        Bytes = decode(Key),
        byte_size(Bytes) =< ?MAX_KEY_BYTES orelse throw(algorithm),
        {Cose, <<>>} = cbor(Bytes),
        Signed = <<AuthData/binary, (crypto:hash(sha256, ClientBytes))/binary>>,
        verify(key(Cose), Signed, decode(Signature)) orelse throw(signature),
        %% Passkeys synced between devices report 0 forever; that is allowed.
        Count > Stored orelse (Count =:= 0 andalso Stored =:= 0) orelse throw(counter),
        {ok, Count}
    end).

%% Each check throws the reason it failed; anything unexpected is `invalid`.
safely(Fun) ->
    try Fun()
    catch
        throw:Reason when is_atom(Reason) -> {error, Reason};
        _:_ -> {error, invalid}
    end.

client_data(Bytes, Type, #{origin := Origin, challenge := Challenge}) ->
    Data = json:decode(Bytes),
    maps:get(~"type", Data) =:= Type orelse throw(type),
    maps:get(~"challenge", Data) =:= Challenge orelse throw(challenge),
    maps:get(~"origin", Data) =:= Origin orelse throw(origin),
    maps:get(~"crossOrigin", Data, false) =:= false orelse throw(origin),
    ok.

authenticator_data(<<SiteHash:32/binary, Flags:8, Count:32, Rest/binary>>, #{origin := Origin}) ->
    SiteHash =:= crypto:hash(sha256, host(Origin)) orelse throw(site),
    Flags band ?UP =/= 0 andalso Flags band ?UV =/= 0 orelse throw(not_verified),
    Flags band (?BE bor ?BS) =/= ?BS orelse throw(invalid),
    {Flags, Count, Rest}.

%% COSE keys: label 1 is the key type, 3 the algorithm, negatives the numbers.
key(#{1 := 2, 3 := -7, -1 := 1, -2 := <<X:32/binary>>, -3 := <<Y:32/binary>>}) ->
    Point = <<4, X/binary, Y/binary>>,
    %% Ask OTP to import the point on the selected curve, without a secret.
    try crypto:compute_key(ecdh, Point, <<1>>, secp256r1) of
        <<_:256>> -> {es256, Point};
        _ -> throw(algorithm)
    catch error:_ -> throw(algorithm) end;
key(#{1 := 1, 3 := -8, -1 := 6, -2 := <<Public:32/binary>>}) -> {eddsa, Public};
key(#{1 := 3, 3 := -257, -1 := <<First, _/binary>> = N, -2 := <<Prefix, _/binary>> = E})
        when byte_size(N) >= 256, byte_size(N) =< 1024, First > 0,
             (byte_size(N) > 256 orelse First >= 128), byte_size(E) =< 4, Prefix > 0 ->
    Exponent = binary:decode_unsigned(E),
    Exponent >= 3 andalso Exponent rem 2 =:= 1 andalso binary:last(N) rem 2 =:= 1
        orelse throw(algorithm),
    {rs256, E, N};
key(_) -> throw(algorithm).

verify({es256, Point}, Message, Signature) -> crypto:verify(ecdsa, sha256, Message, Signature, [Point, secp256r1]);
verify({eddsa, Public}, Message, Signature) -> crypto:verify(eddsa, none, Message, Signature, [Public, ed25519]);
verify({rs256, E, N}, Message, Signature) -> crypto:verify(rsa, sha256, Message, Signature, [E, N]).

expected(Options) ->
    require(is_map(Options), options, expected_map),
    Origin = required(origin, Options),
    Challenge = required(challenge, Options),
    require(valid_origin(Origin), origin, expected_secure_origin),
    require(text(Challenge), challenge, expected_nonempty_text),
    {Origin, Challenge}.

valid_origin(Origin) when is_binary(Origin) ->
    try uri_string:parse(Origin) of
        #{scheme := Scheme, host := Host, path := <<>>} = URI when Host =/= <<>> ->
            Port = maps:get(port, URI, 443),
            maps:without([scheme, host, path, port], URI) =:= #{} andalso
                is_integer(Port) andalso Port > 0 andalso Port =< 65535 andalso
                (Scheme =:= ~"https" orelse (Scheme =:= ~"http" andalso Host =:= ~"localhost"));
        _ -> false
    catch _:_ -> false end;
valid_origin(_) -> false.

text(V) -> is_binary(V) andalso V =/= <<>> andalso unicode:characters_to_binary(V) =:= V.

required(Key, Options) ->
    require(maps:is_key(Key, Options), Key, required),
    maps:get(Key, Options).

require(true, _, _) -> ok;
require(false, Key, Reason) -> error({invalid_option, webauthn, Key, Reason}, []).

host(Origin) -> maps:get(host, uri_string:parse(Origin)).
encode(Bytes) -> base64:encode(Bytes, #{mode => urlsafe, padding => false}).
decode(Text) when is_binary(Text) -> base64:decode(Text, #{mode => urlsafe, padding => false}).

%% ---------------------------------------------------------------------------
%% CBOR, as much as authenticators use: integers, byte and text strings,
%% arrays, maps, tags and the simple values. Returns the value and what follows.

cbor(Bytes) -> cbor(Bytes, 16).
cbor(<<Major:3, Info:5, Rest/binary>>, Depth) ->
    {Argument, After} = argument(Info, Rest),
    case Major of
        0 -> {Argument, After};
        1 -> {-1 - Argument, After};
        2 -> <<Bytes:Argument/binary, Tail/binary>> = After, {Bytes, Tail};
        3 -> <<Text:Argument/binary, Tail/binary>> = After, {Text, Tail};
        4 when Depth > 0 -> items(Argument, After, [], Depth - 1);
        5 when Depth > 0 -> pairs(Argument, After, #{}, Depth - 1);
        6 when Depth > 0 -> cbor(After, Depth - 1);
        M when M >= 4, M =< 6 -> throw(invalid);
        7 when Info =:= 20 -> {false, After};
        7 when Info =:= 21 -> {true, After};
        7 when Info =:= 22 -> {null, After}
    end.

argument(Info, Rest) when Info < 24 -> {Info, Rest};
argument(24, <<N:8, Rest/binary>>) -> {N, Rest};
argument(25, <<N:16, Rest/binary>>) -> {N, Rest};
argument(26, <<N:32, Rest/binary>>) -> {N, Rest};
argument(27, <<N:64, Rest/binary>>) -> {N, Rest}.

%% Every item takes at least one byte, so a count beyond what is left is a lie.
items(Count, Rest, _, _) when Count > byte_size(Rest) -> throw(invalid);
items(0, Rest, Items, _) -> {lists:reverse(Items), Rest};
items(Count, Rest, Items, Depth) ->
    {Item, After} = cbor(Rest, Depth),
    items(Count - 1, After, [Item | Items], Depth).

pairs(Count, Rest, _, _) when Count * 2 > byte_size(Rest) -> throw(invalid);
pairs(0, Rest, Map, _) -> {Map, Rest};
pairs(Count, Rest, Map, Depth) ->
    {Key, AfterKey} = cbor(Rest, Depth),
    {Value, After} = cbor(AfterKey, Depth),
    pairs(Count - 1, After, Map#{Key => Value}, Depth).
