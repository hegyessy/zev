-module(zev_webauthn_tests).
-include_lib("eunit/include/eunit.hrl").

-define(ORIGIN, ~"https://app.example").

expected() -> #{origin => ?ORIGIN, challenge => zev_webauthn:challenge()}.

%% A full round trip for each kind of key a passkey may hold.
round_trip_test_() ->
    [{atom_to_list(Algorithm), fun() ->
        Device = zev_webauthn_test:new(Algorithm),
        Create = expected(),
        {ok, #{id := Id, sign_count := 0} = Passkey} =
            zev_webauthn:register(zev_webauthn_test:create(Device, Create, #{}), Create),
        Get = expected(),
        Answer = zev_webauthn_test:get(Device, Get, #{}),
        ?assertEqual({ok, Id}, zev_webauthn:credential_id(Answer)),
        ?assertEqual({ok, 0}, zev_webauthn:authenticate(Answer, Passkey, Get)),
        %% The same answer is useless for any other challenge.
        ?assertEqual({error, challenge}, zev_webauthn:authenticate(Answer, Passkey, expected()))
    end} || Algorithm <- [es256, eddsa, rs256]].

options_test() ->
    #{challenge := Challenge} = Expected = expected(),
    ?assertEqual(43, byte_size(Challenge)),
    ?assertNotEqual(Challenge, zev_webauthn:challenge()),
    Create = zev_webauthn:creation_options(Expected#{site => ~"Example", user => #{id => ~"u1", name => ~"Ada"}}),
    ?assertMatch(#{rp := #{id := ~"app.example", name := ~"Example"}, challenge := Challenge,
        user := #{id := ~"dTE", name := ~"Ada", displayName := ~"Ada"}, attestation := ~"none",
        authenticatorSelection := #{residentKey := ~"required", userVerification := ~"required"}}, Create),
    ?assertEqual([-7, -8, -257], [Alg || #{alg := Alg} <- maps:get(pubKeyCredParams, Create)]),
    ?assertMatch(#{rpId := ~"app.example", challenge := Challenge, userVerification := ~"required",
        allowCredentials := []}, zev_webauthn:request_options(Expected)),
    %% Both are plain data a page can carry as JSON; a port is not part of the site ID.
    ?assert(is_binary(iolist_to_binary(json:encode(Create)))),
    ?assertMatch(#{rpId := ~"localhost"},
        zev_webauthn:request_options(#{origin => ~"http://localhost:4000", challenge => Challenge})).

%% Each way a registration answer can be wrong is refused for its own reason.
register_refusals_test() ->
    Device = zev_webauthn_test:new(es256),
    Expected = expected(),
    Refused = fun(Reason, Lies) ->
        ?assertEqual({error, Reason}, zev_webauthn:register(zev_webauthn_test:create(Device, Expected, Lies), Expected))
    end,
    Refused(type, #{client => #{type => ~"webauthn.get"}}),
    Refused(challenge, #{client => #{challenge => zev_webauthn:challenge()}}),
    Refused(origin, #{client => #{origin => ~"https://app.example.evil.test"}}),
    Refused(origin, #{client => #{origin => ~"http://app.example"}}),
    Refused(origin, #{client => #{crossOrigin => true}}),
    Refused(site, #{site => ~"evil.test"}),
    %% Present but not verified, verified but not present, and no key attached.
    Refused(not_verified, #{flags => 16#41}),
    Refused(not_verified, #{flags => 16#44}),
    Refused(invalid, #{flags => 16#05}),
    Refused(invalid, #{raw_id => ~"some other id"}),
    %% A key type this app does not accept (P-384 here), and a truncated key.
    Refused(algorithm, #{cose => #{1 => 2, 3 => -35, -1 => 2, -2 => <<0:384>>, -3 => <<0:384>>}}),
    Refused(algorithm, #{cose => #{1 => 2, 3 => -7, -1 => 1, -2 => <<0:128>>, -3 => <<0:256>>}}),
    %% Extension data after the key is tolerated and not stored with it.
    {ok, #{public_key := Plain}} =
        zev_webauthn:register(zev_webauthn_test:create(Device, Expected, #{}), Expected),
    {ok, #{public_key := WithExtension}} =
        zev_webauthn:register(zev_webauthn_test:create(Device, Expected,
            #{flags => 16#C5, extensions => <<16#A1, 16#61, $x, 16#F5>>}), Expected),
    ?assertEqual(Plain, WithExtension).

key_policy_test() ->
    #{cose := #{-1 := N} = Key} = Device = zev_webauthn_test:new(rs256),
    Expected = expected(),
    <<Prefix:255/binary, _>> = N,
    #{cose := #{-3 := <<Y:256>>} = EC} = zev_webauthn_test:new(es256),
    Invalid = [EC#{-3 := <<(Y bxor 1):256>>}, Key#{-2 := <<1>>}, Key#{-2 := <<4>>}, Key#{-2 := <<0, 3>>},
        Key#{-2 := <<1, 0, 0, 0, 1>>}, Key#{-1 := <<Prefix/binary, 2>>},
        Key#{-1 := <<1:2048>>}, Key#{42 => <<0:16384>>},
        #{1 => 2, 3 => -7, -1 => 1, -2 => <<0:256>>, -3 => <<0:256>>}],
    lists:foreach(fun(Cose) ->
        Answer = zev_webauthn_test:create(Device, Expected, #{cose => Cose}),
        ?assertEqual({error, algorithm}, zev_webauthn:register(Answer, Expected))
    end, Invalid),
    Stored = #{id => base64:encode(maps:get(id, Device), #{mode => urlsafe, padding => false}),
               sign_count => 0, public_key => binary:copy(~"A", 3000)},
    ?assertEqual({error, algorithm},
        zev_webauthn:authenticate(zev_webauthn_test:get(Device, Expected, #{}), Stored, Expected)).

cbor_depth_test() ->
    Device = zev_webauthn_test:new(es256),
    Expected = expected(),
    #{~"response" := #{~"attestationObject" := Text} = Response} = Data =
        json:decode(zev_webauthn_test:create(Device, Expected, #{})),
    Options = #{mode => urlsafe, padding => false},
    <<16#A3, Fields/binary>> = base64:decode(Text, Options),
    %% Put two extra values beside the original fields. Siblings have
    %% independent budgets. The outer map consumes one level.
    Register = fun(Container, Depth) ->
        Prefix = binary:copy(Container, Depth),
        Bytes = <<16#A5, Fields/binary, 1, Prefix/binary, 0, 2, Prefix/binary, 0>>,
        Updated = Response#{~"attestationObject" := base64:encode(Bytes, Options)},
        Json = iolist_to_binary(json:encode(Data#{~"response" := Updated})),
        zev_webauthn:register(Json, Expected)
    end,
    lists:foreach(fun(Container) ->
        ?assertMatch({ok, _}, Register(Container, 15)),
        ?assertEqual({error, invalid}, Register(Container, 16))
    end, [<<16#81>>, <<16#A1, 0>>, <<16#C0>>]).

backup_flags_test() ->
    Device = zev_webauthn_test:new(es256),
    Expected = expected(),
    Register = fun(Flags) ->
        zev_webauthn:register(zev_webauthn_test:create(Device, Expected, #{flags => Flags}), Expected)
    end,
    ?assertEqual({error, invalid}, Register(16#55)),
    {ok, #{backup_eligible := true, backed_up := true} = Key} = Register(16#5D),
    Get = fun(Flags) ->
        zev_webauthn:authenticate(zev_webauthn_test:get(Device, Expected, #{flags => Flags}), Key, Expected)
    end,
    ?assertEqual({ok, 0}, Get(16#0D)),
    ?assertEqual({error, invalid}, Get(16#05)),
    ?assertEqual({error, invalid}, Get(16#15)).

authenticate_refusals_test() ->
    Device = zev_webauthn_test:new(es256),
    Create = expected(),
    {ok, Passkey} = zev_webauthn:register(zev_webauthn_test:create(Device, Create, #{}), Create),
    Expected = expected(),
    Refused = fun(Reason, Stored, Lies) ->
        ?assertEqual({error, Reason}, zev_webauthn:authenticate(zev_webauthn_test:get(Device, Expected, Lies), Stored, Expected))
    end,
    Refused(type, Passkey, #{client => #{type => ~"webauthn.create"}}),
    Refused(origin, Passkey, #{client => #{origin => ~"https://evil.test"}}),
    Refused(site, Passkey, #{site => ~"evil.test"}),
    Refused(not_verified, Passkey, #{flags => 16#01}),
    %% Signed over different data, or by a different device with the same ID.
    Refused(signature, Passkey, #{signed => ~"something else entirely, thirty-seven bytes"}),
    Other = (zev_webauthn_test:new(es256))#{id := maps:get(id, Device)},
    ?assertEqual({error, signature},
        zev_webauthn:authenticate(zev_webauthn_test:get(Other, Expected, #{}), Passkey, Expected)),
    %% An answer for one passkey cannot be checked against another's record.
    Stranger = zev_webauthn_test:new(es256),
    ?assertEqual({error, invalid},
        zev_webauthn:authenticate(zev_webauthn_test:get(Stranger, Expected, #{}), Passkey, Expected)),
    %% Counters: must advance once a passkey uses one.
    ?assertEqual({ok, 5}, zev_webauthn:authenticate(zev_webauthn_test:get(Device, Expected, #{count => 5}), Passkey, Expected)),
    Refused(counter, Passkey#{sign_count := 5}, #{count => 5}),
    Refused(counter, Passkey#{sign_count := 5}, #{count => 0}),
    Refused(counter, Passkey#{sign_count := 5}, #{count => 4}).

%% Whatever arrives, the answer is a refusal and never a crash.
garbage_test() ->
    Expected = expected(),
    Passkey = #{id => ~"aWQ", public_key => ~"AA", sign_count => 0},
    B64 = fun(Bytes) -> base64:encode(Bytes, #{mode => urlsafe, padding => false}) end,
    Shaped = fun(Response) -> iolist_to_binary(json:encode(#{rawId => ~"aWQ", type => ~"public-key", response => Response})) end,
    Client = B64(iolist_to_binary(json:encode(#{type => ~"webauthn.create", origin => ?ORIGIN,
        challenge => maps:get(challenge, Expected)}))),
    Inputs = [~"", ~"not json", ~"[]", ~"{}", ~"null", <<255, 0, 1>>, Shaped(#{}),
        Shaped(#{clientDataJSON => ~"!!!", attestationObject => ~"!!!"}),
        Shaped(#{clientDataJSON => Client, attestationObject => B64(<<>>)}),
        %% CBOR that claims a billion items, an unfinished map, and a lone tag.
        Shaped(#{clientDataJSON => Client, attestationObject => B64(<<16#9A, 16#3B9ACA00:32>>)}),
        Shaped(#{clientDataJSON => Client, attestationObject => B64(<<16#BF>>)}),
        Shaped(#{clientDataJSON => Client, attestationObject => B64(<<16#C0>>)}),
        Shaped(#{clientDataJSON => B64(~"{}"), authenticatorData => B64(<<0:296>>), signature => B64(<<>>)})],
    [begin
        ?assertMatch({error, _}, zev_webauthn:register(Input, Expected)),
        ?assertMatch({error, _}, zev_webauthn:authenticate(Input, Passkey, Expected))
     end || Input <- Inputs],
    ?assertEqual({error, invalid}, zev_webauthn:credential_id(~"{}")),
    ?assertEqual({error, invalid}, zev_webauthn:credential_id(~"{\"rawId\":7}")).

invalid_configuration_test() ->
    E = expected(),
    ?assertError({invalid_option, webauthn, origin, required}, zev_webauthn:register(~"{}", #{})),
    ?assertError({invalid_option, webauthn, id, required}, zev_webauthn:authenticate(~"{}", #{}, E)),
    ?assertError({invalid_option, webauthn, challenge, required},
        zev_webauthn:request_options(maps:remove(challenge, E))),
    lists:foreach(fun(O) ->
        ?assertError({invalid_option, webauthn, origin, _}, zev_webauthn:request_options(E#{origin := O}))
    end, [~"http://app.test", ~"invalid", ~"https://a@b", ~"https://a/path", ~"https://a:65536"]),
    Make = fun(N) -> zev_webauthn:creation_options(E#{site => ~"Example",
        user => #{name => ~"user", id => binary:copy(<<255>>, N)}}) end,
    ?assertError({invalid_option, webauthn, id, _}, Make(0)),
    ?assertMatch(#{user := _}, Make(64)),
    ?assertError({invalid_option, webauthn, id, _}, Make(65)).

cbor_values_test() ->
    Device = zev_webauthn_test:new(es256),
    Expected = expected(),
    #{~"response" := #{~"attestationObject" := Text} = Response} = Data =
        json:decode(zev_webauthn_test:create(Device, Expected, #{})),
    Options = #{mode => urlsafe, padding => false},
    <<16#A3, Fields/binary>> = base64:decode(Text, Options),
    %% One optional field with three simple values and two long integers.
    Extra = <<16#85, 16#F4, 16#F5, 16#F6, 16#1A, 70000:32, 16#1B, 5000000000:64>>,
    Bytes = <<16#A4, Fields/binary, 1, Extra/binary>>,
    Updated = Response#{~"attestationObject" := base64:encode(Bytes, Options)},
    Json = iolist_to_binary(json:encode(Data#{~"response" := Updated})),
    ?assertMatch({ok, _}, zev_webauthn:register(Json, Expected)).
