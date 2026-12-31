-module(zev_origin_tests).
-include_lib("eunit/include/eunit.hrl").

strict_origins_test() ->
    [?assert(zev_origin:valid(O)) || O <- [<<"https://app.test">>, <<"http://localhost:4000">>,
        <<"http://[::1]:4000">>, <<"https://xn--bcher-kva.example">>, <<"https://my--app.example">>]],
    [?assertNot(zev_origin:valid(O)) || O <- [<<"null">>, <<"*">>, <<"https://app.test/">>,
        <<"https://app.test\n">>, <<"https://app.test?x">>, <<"https://app.test#x">>,
        <<"https://user@app.test">>, <<"https://app..test">>, <<"https://-app.test">>,
        <<"https://app.test:65536">>, <<"https://app.test:0">>, <<"file://app.test">>]],
    ?assert(zev_origin:loopback(<<"http://[::1]:4000">>)),
    ?assertNot(zev_origin:loopback(<<"http://localhost.evil.test:4000">>)).

origin_takes_precedence_over_referer_test() ->
    Allowed = [<<"https://app.test">>],
    ?assert(zev_origin:matches(#{<<"referer">> => <<"https://app.test/page?x=y">>}, Allowed)),
    ?assertNot(zev_origin:matches(#{<<"origin">> => <<"null">>,
        <<"referer">> => <<"https://app.test/page">>}, Allowed)),
    [?assertNot(zev_origin:matches(#{<<"referer">> => R}, Allowed)) || R <-
        [<<"https://app.test@evil.test/">>, <<"https://user@app.test/">>, <<"/relative">>,
         <<"https://app.test/page#fragment">>, <<"https://app.test:443/page">>]].
