-module(zev_options_tests).
-include_lib("eunit/include/eunit.hrl").

option_contract_test() ->
    ?assertEqual(ok, zev_options:allowed(#{port => 0}, [port], startup)),
    ?assertEqual(0, zev_options:required(#{port => 0}, port, startup)),
    ?assertError({invalid_option, startup, port, required},
        zev_options:required(#{}, port, startup)),
    ?assertError({invalid_option, startup, options, expected_map},
        zev_options:required([], port, startup)),
    ?assertError({invalid_option, startup, options, {unknown_keys, [alpha, zeta]}},
        zev_options:allowed(#{zeta => true, alpha => true, port => 0}, [port], startup)).

supplied_values_are_not_in_exceptions_test() ->
    Secret = <<"secret-option-value">>,
    Calls = [{allowed, fun() -> zev_options:allowed(Secret, [], startup) end},
        {allowed, fun() -> zev_options:allowed(#{typo => Secret}, [], startup) end},
        {required, fun() -> zev_options:required(Secret, port, startup) end}],
    [try Call() of _ -> error(expected_exception)
     catch error:{invalid_option, _, _, _} = Reason:Stack ->
        ?assertMatch([{zev_options, Function, 3, _} | _], Stack),
        ?assertEqual(nomatch, binary:match(term_to_binary({Reason, Stack}), Secret))
     end || {Function, Call} <- Calls].
