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

%% A browser never writes a scheme's default port, so a configured origin that
%% spells it out must become the one it does send. Other ports stay significant.
canonical_origin_test_() ->
    [?_assertEqual({Configured, Canonical}, {Configured, zev_origin:canonical(Configured)}) ||
        {Configured, Canonical} <- [
            {~"https://app.test:443", ~"https://app.test"},
            {~"http://app.test:80", ~"http://app.test"},
            {~"http://localhost:80", ~"http://localhost"},
            {~"http://[::1]:80", ~"http://[::1]"},
            {~"https://app.test:0443", ~"https://app.test"},
            {~"https://app.test:08443", ~"https://app.test:8443"},
            %% The other scheme's default is an ordinary port.
            {~"https://app.test:80", ~"https://app.test:80"},
            {~"http://app.test:443", ~"http://app.test:443"},
            {~"https://app.test:8443", ~"https://app.test:8443"},
            {~"https://app.test", ~"https://app.test"},
            {~"http://localhost:4000", ~"http://localhost:4000"},
            {~"http://[::1]:4000", ~"http://[::1]:4000"},
            {~"https://xn--bcher-kva.example", ~"https://xn--bcher-kva.example"}]].

%% Only configuration is normalised. A request is still compared byte for byte.
configured_default_port_matches_browser_test() ->
    Allowed = [zev_origin:canonical(~"https://app.test:443")],
    ?assert(zev_origin:matches(#{~"origin" => ~"https://app.test"}, Allowed)),
    ?assert(zev_origin:matches(#{~"referer" => ~"https://app.test/page?x=y"}, Allowed)),
    [?assertNot(zev_origin:matches(Headers, Allowed)) || Headers <- [
        #{~"origin" => ~"https://app.test:443"}, #{~"origin" => ~"https://app.test:444"},
        #{~"origin" => ~"http://app.test"}, #{~"referer" => ~"https://app.test:443/page"}]],
    ?assertNot(zev_origin:matches(#{~"origin" => ~"https://app.test"},
        [zev_origin:canonical(~"https://app.test:8443")])).
