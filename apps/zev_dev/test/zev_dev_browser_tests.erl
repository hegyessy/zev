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

%% `</body>` is also ordinary text in places an HTML parser does not read as
%% markup. A script tag written there breaks the page's own script or vanishes
%% into a comment, so only the document's real closing tag counts.
closing_body_tag_test_() ->
    [?_test(begin
        Html = <<Before/binary, Rest/binary>>,
        #{body := Body} = zev_dev_browser:inject(zev_http:html(Html), ~"GET", ~"v", options()),
        %% The page is intact around one inserted tag, which sits before `Rest`.
        ?assertEqual([Before, Rest], re:split(iolist_to_binary(Body),
            ~B"<script data-events-url=[^>]*></script>\n"))
    end) || {Before, Rest} <- closing_body_cases()].

closing_body_cases() -> [
    %% An inline script that mentions the tag in a string, before the real one.
    {~B|<!doctype html><html><head><script>var end = "</body>";</script></head><body>Page|,
     ~B|</body></html>|},
    %% A comment before the real tag, and a comment and a script after it.
    {~B|<!doctype html><html><body><!-- before </body> -->Page|,
     ~B|</body><!-- after </body> --></html>|},
    {~B|<html><body>Page|, ~B|</body><script>render('</body>')</script></html>|},
    %% Other text an HTML parser does not read as tags.
    {~B|<html><head><title></body></title><style>a::after { content: "</body>" }</style></head>
<body><textarea></body></textarea><a title="</body>" data-mark='>'>x</a>|, ~B|</body></html>|},
    %% Tag names are not case sensitive, and a closing tag may hold white space.
    {~B|<HTML><HEAD><SCRIPT>var end = "</BODY>";</SCRIPT></HEAD><BODY>Page|, <<"</BODY\n></HTML>">>},
    {~B|<html><body>one</body>two|, ~B|</body></html>|},
    %% Inline SVG closes these elements with `/>`: there is no text to skip.
    {~B|<html><body><svg><style/><title/><script href="a.js"/></svg><p>Page</p>|, ~B|</body></html>|}].

%% Without a closing tag of its own, a document is left alone, as a fragment is.
no_closing_body_tag_test_() ->
    [?_assertEqual(Response, zev_dev_browser:inject(Response, ~"GET", ~"v", options())) ||
        Response <- [zev_http:html(Html) || Html <- [
            ~B|<!doctype html><html><head><title>Notes</title></head><p>Page|,
            ~B|<html><script>var end = "</body>";</script><p>Page|,
            ~B|<html><body>Page<!-- </body></html>|,
            ~B|<html><body>Page</body|]]].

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
