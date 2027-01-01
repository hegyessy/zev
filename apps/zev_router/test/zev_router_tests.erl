-module(zev_router_tests).
-include_lib("eunit/include/eunit.hrl").

declaration_errors_test() ->
    ?assertError({invalid_route, {~"GET", ~"/"}}, zev_router:compile([{~"GET", ~"/"}])),
    ?assertError({invalid_route, {get, ~"/", home}}, zev_router:compile([{get, ~"/", home}])),
    ?assertError(invalid_routes, zev_router:compile(invalid)),
    ?assertError(invalid_routes, zev_router:compile([{~"GET", ~"/", home} | invalid])),
    Router = zev_router:compile([{~"GET", ~"/", home}]),
    ?assertEqual({method_not_allowed, [~"GET", ~"HEAD"]},
                 zev_router:match(Router, ~"get", ~"/")).

literal_restrictions_test() ->
    lists:foreach(fun(Char) ->
        Path = <<"/a", Char, "b">>,
        ?assertError({invalid_route_path, Path}, zev_router:compile([{~"GET", Path, page}])),
        ?assertError({invalid_route_path, Path}, zev_router:path(Path, #{}))
    end, " ?#%").

duplicate_location_test() ->
    try zev_router:compile([{~"GET", ~"/a/:id", first}, {~"GET", ~"/a/:name", second}]) of
        _ -> ?assert(false)
    catch error:{duplicate_route, ~"GET"} = Reason:Stack ->
        Message = unicode:characters_to_binary(erl_error:format_exception(error, Reason, Stack)),
        ?assertNotEqual(nomatch, binary:match(Message, ~"/a/:name"))
    end.

static_and_parameter_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/users/:id">>, user},
                            {<<"GET">>, <<"/users/me">>, me}]),
    ?assertEqual({ok, me, #{}}, zev_router:match(R, <<"GET">>, <<"/users/me">>)),
    ?assertEqual({ok, user, #{<<"id">> => <<"42">>}},
        zev_router:match(R, <<"GET">>, <<"/users/42">>)),
    ?assertEqual(not_found, zev_router:match(R, <<"GET">>, <<"/users/">>)).

static_dead_end_can_fall_back_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/users/new/edit">>, edit},
                            {<<"GET">>, <<"/users/:id">>, user}]),
    ?assertEqual({ok, user, #{<<"id">> => <<"new">>}},
        zev_router:match(R, <<"GET">>, <<"/users/new">>)).

method_mismatch_does_not_fall_back_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/users/:id">>, public},
                            {<<"POST">>, <<"/users/admin">>, protected}]),
    ?assertEqual({method_not_allowed, [<<"POST">>]},
        zev_router:match(R, <<"GET">>, <<"/users/admin">>)).

root_and_slashes_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/">>, root},
                            {<<"GET">>, <<"/a">>, a}]),
    ?assertEqual({ok, root, #{}}, zev_router:match(R, <<"GET">>, <<"/">>)),
    ?assertEqual(not_found, zev_router:match(R, <<"GET">>, <<"/a/">>)),
    ?assertEqual(not_found, zev_router:match(R, <<"GET">>, <<"//a">>)).

head_and_allow_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/">>, get}, {<<"POST">>, <<"/">>, post}]),
    ?assertEqual({ok, get, #{}}, zev_router:match(R, <<"HEAD">>, <<"/">>)),
    ?assertEqual({method_not_allowed, [<<"GET">>, <<"HEAD">>, <<"POST">>]},
        zev_router:match(R, <<"DELETE">>, <<"/">>)),
    R2 = zev_router:compile([{<<"GET">>, <<"/">>, get}, {<<"HEAD">>, <<"/">>, head}]),
    ?assertEqual({ok, head, #{}}, zev_router:match(R2, <<"HEAD">>, <<"/">>)).

decode_once_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/:name">>, hello}]),
    ?assertEqual({ok, hello, #{<<"name">> => <<"a b+c">>}},
        zev_router:match(R, <<"GET">>, <<"/a%20b+c">>)),
    ?assertEqual({ok, hello, #{<<"name">> => <<"%2F">>}},
        zev_router:match(R, <<"GET">>, <<"/%252F">>)).

bad_paths_test_() ->
    R = zev_router:compile([{<<"GET">>, <<"/:id">>, value}]),
    [?_assertEqual({error, bad_path}, zev_router:match(R, <<"GET">>, Path)) ||
        Path <- [<<>>, <<"relative">>, <<"/%">>, <<"/%0">>, <<"/%GG">>,
            <<"/%2f">>, <<"/%5C">>, <<"/a\\b">>, <<"/%00">>, <<"/%7f">>,
            <<"/.">>, <<"/..">>, <<"/%2e%2e">>, <<"/x?y">>, <<"/x#y">>,
            <<"/a b">>, <<"/", (binary:copy(<<"a">>, 8192))/binary>>,
            iolist_to_binary(lists:duplicate(129, <<"/a">>))]].

%% A method that is not a binary is a method no route declares. It gets one of
%% the documented answers rather than an exception that holds the router.
non_binary_method_test_() ->
    Marker = ~"TARGET-MARKER",
    R = zev_router:compile([{~"GET", ~"/", {Marker, fun() -> Marker end}},
                            {~"POST", ~"/items/:id", Marker}]),
    [[?_assertEqual({method_not_allowed, [~"GET", ~"HEAD"]}, zev_router:match(R, Method, ~"/")),
      ?_assertEqual({method_not_allowed, [~"POST"]}, zev_router:match(R, Method, ~"/items/1")),
      ?_assertEqual(not_found, zev_router:match(R, Method, ~"/missing")),
      ?_assertEqual({error, bad_path}, zev_router:match(R, Method, "/"))]
     || Method <- [get, 'GET', "GET", undefined, 1, [~"GET"], {~"GET"}]].

configuration_errors_test() ->
    ?assertError({duplicate_route, <<"GET">>}, zev_router:compile([
        {<<"GET">>, <<"/:a">>, first}, {<<"GET">>, <<"/:b">>, second}])),
    ?assertError({invalid_parameter, <<"a">>},
        zev_router:compile([{<<"GET">>, <<"/:a/:a">>, bad}])),
    ?assertError({invalid_parameter, <<>>},
        zev_router:compile([{<<"GET">>, <<"/:">>, bad}])),
    ?assertError({invalid_method, <<"get">>},
        zev_router:compile([{<<"get">>, <<"/">>, bad}])),
    ?assertError({invalid_route_path, <<"/%61">>},
        zev_router:compile([{<<"GET">>, <<"/%61">>, bad}])).

parameter_names_can_differ_by_method_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/:id">>, get},
                            {<<"POST">>, <<"/:name">>, post}]),
    ?assertEqual({ok, post, #{<<"name">> => <<"42">>}},
        zev_router:match(R, <<"POST">>, <<"/42">>)).

route_inventory_test() ->
    Target = #{handler => fun(X) -> X end, token => make_ref()},
    Declared = [{<<"POST">>, <<"/users/:name">>, Target},
        {<<"GET">>, <<"/users/:id">>, user},
        {<<"GET">>, <<"/users/:id/posts">>, posts},
        {<<"GET">>, <<"/users/:name/avatar">>, avatar},
        {<<"GET">>, <<"/users/me/edit">>, edit},
        {<<"HEAD">>, <<"/users/me/edit">>, head},
        {<<"GET">>, <<"/a/">>, trailing},
        {<<"GET">>, <<"//a">>, doubled},
        {<<"GET">>, <<"/café"/utf8>>, unicode},
        {<<"GET">>, <<"/">>, root}],
    Expected = [{<<"GET">>, <<"/">>, root},
        {<<"GET">>, <<"//a">>, doubled},
        {<<"GET">>, <<"/a/">>, trailing},
        {<<"GET">>, <<"/café"/utf8>>, unicode},
        {<<"GET">>, <<"/users/:id">>, user},
        {<<"GET">>, <<"/users/:id/posts">>, posts},
        {<<"POST">>, <<"/users/:name">>, Target},
        {<<"GET">>, <<"/users/:name/avatar">>, avatar},
        {<<"GET">>, <<"/users/me/edit">>, edit},
        {<<"HEAD">>, <<"/users/me/edit">>, head}],
    R = zev_router:compile(Declared),
    ?assertEqual(Expected, zev_router:routes(R)),
    ?assertEqual(Expected, zev_router:routes(zev_router:compile(lists:reverse(Declared)))),
    Rebuilt = zev_router:compile(zev_router:routes(R)),
    [?assertEqual(zev_router:match(R, Method, Path), zev_router:match(Rebuilt, Method, Path)) ||
        Method <- [<<"GET">>, <<"POST">>, <<"HEAD">>, <<"OPTIONS">>],
        Path <- [<<"/">>, <<"//a">>, <<"/a/">>, <<"/café"/utf8>>, <<"/users/42">>,
            <<"/users/42/posts">>, <<"/users/42/avatar">>, <<"/users/me">>, <<"/users/me/edit">>]],
    ?assertEqual([], zev_router:routes(zev_router:compile([]))).

hostile_input_does_not_create_atoms_test() ->
    R = zev_router:compile([{<<"GET">>, <<"/:id">>, value}]),
    _ = zev_router:match(R, <<"UNKNOWN">>, <<"/warmup">>),
    Before = erlang:system_info(atom_count),
    lists:foreach(fun(N) ->
        Path = <<"/untrusted_", (integer_to_binary(N))/binary>>,
        {ok, value, _} = zev_router:match(R, <<"GET">>, Path),
        {method_not_allowed, _} = zev_router:match(R, Path, Path)
    end, lists:seq(1, 1000)),
    ?assertEqual(Before, erlang:system_info(atom_count)).
