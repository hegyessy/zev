-module(zev_dev_browser_tests).
-include_lib("eunit/include/eunit.hrl").

options() -> #{client => <<"/_zev/dev/test/client.js">>, version_url => <<"/_zev/dev/test/version">>, script => <<"test script">>}.
html() -> zev_http:html(<<"<!doctype html><html><body>Page</body></html>">>).

injection_test() ->
    Original = zev_http:header(<<"etag">>, <<"old">>, html()),
    #{body := Body, headers := Headers} = zev_dev_browser:inject(Original, <<"GET">>, <<"version-one">>, options()),
    Html = iolist_to_binary(Body),
    contains(Html, <<"data-version=\"version-one\"">>),
    contains(Html, <<"data-auto=\"true\"">>),
    contains(Html, <<"</script>\n</body>">>),
    ?assertEqual(<<"no-store">>, maps:get(<<"cache-control">>, Headers)),
    ?assertNot(maps:is_key(<<"etag">>, Headers)),
    #{body := Post} = zev_dev_browser:inject(html(), <<"POST">>, <<"v">>, options()),
    contains(iolist_to_binary(Post), <<"data-auto=\"false\"">>).

unchanged_responses_test_() ->
    [?_assertEqual(Response, zev_dev_browser:inject(Response, <<"GET">>, <<"v">>, options())) || Response <-
        [zev_http:json(#{html => <<"<body>hi</body>">>}), zev_http:html(<<"<article>fragment</article>">>),
         zev_http:header(<<"content-encoding">>, <<"gzip">>, html()),
         zev_http:header(<<"content-disposition">>, <<"attachment">>, html()),
         zev_http:header(<<"content-security-policy">>, <<"sandbox; default-src 'none'">>, html())]].

policy_test() ->
    Policy = zev_dev_browser:policy(<<"default-src 'none'; style-src 'self'; frame-ancestors 'none'; form-action 'self'">>, <<"testnonce">>),
    contains(Policy, <<"script-src-elem 'nonce-testnonce'">>),
    contains(Policy, <<"connect-src 'self'">>),
    contains(Policy, <<"frame-ancestors 'none'">>),
    contains(Policy, <<"form-action 'self'">>),
    ?assertEqual(nomatch, binary:match(Policy, <<"unsafe-">>)),
    Existing = zev_dev_browser:policy(<<"default-src https://cdn.example; script-src-elem 'nonce-app'; connect-src https://api.example">>, <<"dev">>),
    contains(Existing, <<"'nonce-app'">>), contains(Existing, <<"'nonce-dev'">>),
    contains(Existing, <<"https://api.example">>),
    Legacy = zev_dev_browser:policy(<<"script-src 'unsafe-inline'">>, <<"dev">>),
    contains(Legacy, <<"script-src-elem 'self' 'unsafe-inline'">>),
    ?assertEqual(<<"frame-ancestors 'none'">>, zev_dev_browser:policy(<<"frame-ancestors 'none'">>, <<"n">>)),
    ?assertEqual(undefined, zev_dev_browser:policy(undefined, <<"n">>)),
    ?assertEqual(unsupported, zev_dev_browser:policy(<<"default-src 'none', default-src 'self'">>, <<"n">>)).

endpoints_test() ->
    App = fun(_) -> error(should_not_dispatch) end,
    Ctx = #{request => #{path => <<"/_zev/dev/test/version">>, method => <<"GET">>}},
    #{status := 200, body := Body} = zev_dev_browser:overlay(Ctx, App, <<"v2">>, options()),
    ?assertEqual(#{<<"version">> => <<"v2">>}, json:decode(iolist_to_binary(Body))),
    ?assertMatch(#{status := 405}, zev_dev_browser:overlay(Ctx#{request =>
        #{path => <<"/_zev/dev/test/version">>, method => <<"POST">>}}, App, <<"v">>, options())).

contains(Body, Text) -> ?assertNotEqual(nomatch, binary:match(Body, Text)).
