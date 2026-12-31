-module(zev_router_path_tests).
-include_lib("eunit/include/eunit.hrl").

encoding_test_() ->
    Vectors = [{<<"Ada Lovelace">>, <<"Ada%20Lovelace">>},
        {<<"Zo", 195, 171>>, <<"Zo%C3%AB">>},
        {<<"a+b">>, <<"a%2Bb">>}, {<<"%2F">>, <<"%252F">>},
        {<<"100%">>, <<"100%25">>}, {<<"a?b#c&d">>, <<"a%3Fb%23c%26d">>},
        {<<"a:b@c">>, <<"a%3Ab%40c">>}, {<<"-._~09">>, <<"-._~09">>},
        {<<255>>, <<"%FF">>}],
    [{binary_to_list(Encoded), fun() ->
        Path = zev_router:path(<<"/members/:id">>, #{<<"id">> => Value}),
        ?assertEqual(<<"/members/", Encoded/binary>>, Path),
        Router = zev_router:compile([{<<"GET">>, <<"/members/:id">>, profile}]),
        ?assertEqual({ok, profile, #{<<"id">> => Value}}, zev_router:match(Router, <<"GET">>, Path))
    end} || {Value, Encoded} <- Vectors].

invalid_segment_test_() ->
    [?_assertError({invalid_path_parameter, <<"id">>, invalid_segment},
        zev_router:path(<<"/members/:id">>, #{<<"id">> => Value})) ||
        Value <- [<<>>, <<".">>, <<"..">>, <<"a/b">>, <<"a\\b">>, <<0>>, <<31>>, <<127>>, 42, "Ada"]].

parameters_test() ->
    ?assertError({invalid_path_parameters, {missing, [<<"id">>]}},
        zev_router:path(<<"/members/:id">>, #{})),
    ?assertError({invalid_path_parameters, {unexpected, [id]}},
        zev_router:path(<<"/members/:id">>, #{<<"id">> => <<"1">>, id => <<"1">>})),
    ?assertEqual(<<"/teams/blue%20sky/members/Ada">>,
        zev_router:path(<<"/teams/:team/members/:id">>,
            #{<<"id">> => <<"Ada">>, <<"team">> => <<"blue sky">>})),
    ?assertError({invalid_parameter, <<"id">>},
        zev_router:path(<<"/:id/:id">>, #{<<"id">> => <<"1">>})).

literal_and_prefix_test() ->
    ?assertEqual(<<"/">>, zev_router:path(<<"/">>, #{})),
    ?assertEqual(<<"/zev/">>, zev_router:path(<<"/zev">>, <<"/">>, #{})),
    ?assertEqual(<<"/docs/routing">>,
        zev_router:path(<<"/">>, <<"/docs/:slug">>, #{<<"slug">> => <<"routing">>})),
    ?assertEqual(<<"/zev/docs/routing">>,
        zev_router:path(<<"/zev">>, <<"/docs/:slug">>, #{<<"slug">> => <<"routing">>})),
    ?assertEqual(<<"/a//b/">>, zev_router:path(<<"/a//b/">>, #{})),
    ?assertEqual(<<"/caf%C3%A9">>, zev_router:path(<<"/caf", 195, 169>>, #{})),
    ?assertError({invalid_path_prefix, trailing_slash}, zev_router:path(<<"/zev/">>, <<"/">>, #{})),
    ?assertError({invalid_path_prefix, expected_literal_path}, zev_router:path(<<"/:site">>, <<"/">>, #{})),
    ?assertError({invalid_route_path, <<"docs/:slug">>},
        zev_router:path(<<"/zev">>, <<"docs/:slug">>, #{<<"slug">> => <<"routing">>})),
    ?assertError({invalid_generated_path, network_path}, zev_router:path(<<"//example.org/a">>, #{})),
    ?assertError({invalid_route_path, <<"/a%20b">>}, zev_router:path(<<"/a%20b">>, #{})).

encoded_length_test() ->
    Value = binary:copy(<<" ">>, 3000),
    ?assertError({invalid_generated_path, too_long}, zev_router:path(<<"/members/:id">>, #{<<"id">> => Value})).

construction_is_not_route_verification_test() ->
    Path = zev_router:path(<<"/members/:id">>, #{<<"id">> => <<"new">>}),
    Router = zev_router:compile([{<<"GET">>, <<"/members/:id">>, profile},
        {<<"GET">>, <<"/members/new">>, new_form}]),
    ?assertEqual({ok, new_form, #{}}, zev_router:match(Router, <<"GET">>, Path)),
    ?assertEqual({method_not_allowed, [<<"GET">>, <<"HEAD">>]},
        zev_router:match(Router, <<"POST">>, Path)).

all_allowed_bytes_round_trip_test() ->
    Router = zev_router:compile([{<<"GET">>, <<"/:id">>, value}]),
    lists:foreach(fun(Byte) ->
        Value = <<"x", Byte>>,
        Path = zev_router:path(<<"/:id">>, #{<<"id">> => Value}),
        ?assertEqual({ok, value, #{<<"id">> => Value}}, zev_router:match(Router, <<"GET">>, Path))
    end, [C || C <- lists:seq(32, 255), C =/= 127, C =/= $/, C =/= $\\]).

prefix_registration_test() ->
    Pattern = <<"/members/:id">>,
    Prefix = <<"/caf", 195, 169>>,
    Declaration = zev_router:prefix(Prefix, Pattern),
    ?assertEqual(<<Prefix/binary, Pattern/binary>>, Declaration),
    Router = zev_router:compile([{<<"GET">>, Declaration, member}]),
    Path = zev_router:path(Prefix, Pattern, #{<<"id">> => <<"Ada Lovelace">>}),
    ?assertEqual(<<"/caf%C3%A9/members/Ada%20Lovelace">>, Path),
    ?assertEqual({ok, member, #{<<"id">> => <<"Ada Lovelace">>}}, zev_router:match(Router, <<"GET">>, Path)),
    ?assertEqual(Pattern, zev_router:prefix(<<>>, Pattern)),
    ?assertEqual(Pattern, zev_router:prefix(<<"/">>, Pattern)),
    ?assertEqual(<<"/zev/a//b/">>, zev_router:prefix(<<"/zev">>, <<"/a//b/">>)).

invalid_prefix_test_() ->
    [?_assertError({invalid_path_prefix, Reason}, zev_router:prefix(Value, <<"/">>)) ||
        {Value, Reason} <- [{<<"/zev/">>, trailing_slash}, {<<"//host">>, network_path},
            {"/zev", expected_binary}, {<<"relative">>, expected_literal_path},
            {<<"/a%20b">>, expected_literal_path}, {<<"/..">>, expected_literal_path},
            {<<"/:site">>, expected_literal_path}, {<<"/:bad!">>, expected_literal_path}]].

input_errors_test() ->
    ?assertError({invalid_path_parameters, expected_map}, zev_router:path(<<"/:id">>, [])),
    ?assertError({invalid_route_path, undefined}, zev_router:path(undefined, #{})),
    ?assertError({invalid_parameter, <<>>}, zev_router:path(<<"/:">>, #{})),
    ?assertError({invalid_parameter, <<"9id">>}, zev_router:path(<<"/:9id">>, #{})),
    ?assertError({invalid_path_parameters, {missing, [<<"a">>, <<"z">>]}},
        zev_router:path(<<"/:z/:a">>, #{})),
    ?assertError({invalid_path_parameters, {unexpected, [<<"a">>, <<"z">>]}},
        zev_router:path(<<"/">>, #{<<"z">> => <<"unused">>, <<"a">> => <<"unused">>})).

path_limits_test() ->
    Value = binary:copy(<<"a">>, 8191),
    Path = zev_router:path(<<"/:id">>, #{<<"id">> => Value}),
    ?assertEqual(8192, byte_size(Path)),
    ?assertError({invalid_generated_path, too_long},
        zev_router:path(<<"/:id">>, #{<<"id">> => <<Value/binary, "a">>})),
    ?assertError({invalid_generated_path, too_long},
        zev_router:path(<<"/:id">>, #{<<"id">> => binary:copy(<<"a">>, 8193)})),
    ?assertError({invalid_generated_path, too_long},
        zev_router:path(<<"/zev">>, <<"/:id">>, #{<<"id">> => Value})),
    Pattern = iolist_to_binary(lists:duplicate(128, <<"/a">>)),
    ?assertEqual(Pattern, zev_router:path(Pattern, #{})),
    TooManySegments = <<Pattern/binary, "/a">>,
    ?assertError({invalid_route_path, TooManySegments}, zev_router:path(TooManySegments, #{})).

path_values_do_not_create_atoms_test() ->
    _ = zev_router:path(<<"/:id">>, #{<<"id">> => <<"warmup">>}),
    Before = erlang:system_info(atom_count),
    lists:foreach(fun(N) ->
        _ = zev_router:path(<<"/:id">>, #{<<"id">> => <<"untrusted_", (integer_to_binary(N))/binary>>})
    end, lists:seq(1, 1000)),
    ?assertEqual(Before, erlang:system_info(atom_count)).
