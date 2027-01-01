-module(zev_test_tests).
-include_lib("eunit/include/eunit.hrl").

form_and_cookie_journey_test() ->
    dependencies(),
    zev_test:with_app(zev_test_client_app, #{}, fun(Client0) ->
        {First, Client1} = zev_test:get(Client0, ~"/preferences"),
        ?assertEqual(200, maps:get(status, First)),
        ?assertEqual(#{}, zev_test:cookies(Client0)),
        ?assertEqual(1, map_size(zev_test:cookies(Client1))),
        Form = zev_test:form(First, ~"/preferences"),
        {Saved, Client2} = zev_test:submit(Client1, Form, #{~"name" => ~"Ada & Bob"}),
        ?assertMatch(#{status := 303, headers := #{~"location" := ~"/preferences"}}, Saved),
        ?assertEqual(<<>>, zev_test:body(Saved)),
        {Read, _} = zev_test:follow(Client2, Saved, 1),
        ?assertNotEqual(nomatch, binary:match(zev_test:body(Read), ~"Ada & Bob")),
        {Other, _} = zev_test:get(Client0, ~"/preferences"),
        ?assertEqual(nomatch, binary:match(zev_test:body(Other), ~"Ada & Bob")),
        {Stale, _} = zev_test:submit(Client2, Form, #{~"name" => ~"Old", ~"revision" => ~"stale"}),
        ?assertEqual(409, maps:get(status, Stale))
    end).

login_renewal_logout_test() ->
    dependencies(),
    zev_test:with_app(zev_test_client_app, #{}, fun(Client0) ->
        {First, Client1} = zev_test:get(Client0, ~"/preferences"),
        #{fields := Fields} = zev_test:form(First, ~"/preferences"),
        Login = #{method => post, action => ~"/login", fields => Fields},
        {SignedIn, Client2} = zev_test:submit(Client1, Login, #{}),
        ?assertEqual(303, maps:get(status, SignedIn)),
        ?assertNotEqual(zev_test:cookies(Client1), zev_test:cookies(Client2)),
        {OldToken, _} = zev_test:submit(Client2, Login, #{}),
        ?assertEqual(403, maps:get(status, OldToken)),
        {Read, Client3} = zev_test:follow(Client2, SignedIn, 1),
        ?assertNotEqual(nomatch, binary:match(zev_test:body(Read), ~"Signed in")),
        #{fields := NewFields} = zev_test:form(Read, ~"/preferences"),
        ?assertNotEqual(maps:get(~"csrf", Fields), maps:get(~"csrf", NewFields)),
        {LoggedOut, Client4} = zev_test:submit(Client3,
            #{method => post, action => ~"/logout", fields => NewFields}, #{}),
        ?assertEqual(#{}, zev_test:cookies(Client4)),
        ?assertMatch(#{cookies := #{~"__Host-zev_client_test" := {<<>>, #{max_age := 0}}}}, LoggedOut),
        {After, _} = zev_test:get(Client4, ~"/preferences"),
        ?assertEqual(nomatch, binary:match(zev_test:body(After), ~"Signed in"))
    end).

raw_requests_are_not_repaired_test() ->
    dependencies(),
    zev_test:with_app(zev_test_client_app, #{}, fun(Client0) ->
        {First, Client} = zev_test:get(Client0, ~"/preferences"),
        Form = zev_test:form(First, ~"/preferences"),
        Token = maps:get(~"csrf", maps:get(fields, Form)),
        Headers = #{~"origin" => ~"https://app.test",
            ~"content-type" => ~"application/x-www-form-urlencoded"},
        GoodBody = iolist_to_binary(uri_string:compose_query([
            {~"csrf", Token}, {~"revision", ~"v1"}, {~"name", ~"Ada"}])),
        Cases = [
            {403, #{body => GoodBody}},
            {403, #{headers => Headers, body => ~"name=Ada"}},
            {403, #{headers => Headers#{~"origin" => ~"https://wrong.test"}, body => GoodBody}},
            {403, #{headers => Headers#{~"cookie" => <<>>}, body => GoodBody}},
            {403, #{headers => maps:remove(~"content-type", Headers), body => GoodBody}},
            {400, #{headers => Headers, body => <<GoodBody/binary, "&broken=%">>}},
            {403, #{headers => Headers#{~"x-csrf-token" => Token}, body => GoodBody}}
        ],
        [begin {Response, _} = zev_test:request(Client, post, ~"/preferences", Fields),
            ?assertEqual(Status, maps:get(status, Response)) end || {Status, Fields} <- Cases],
        {Wrong, _} = zev_test:submit(Client, Form, #{~"csrf" => ~"wrong", ~"name" => ~"Ada"}),
        ?assertEqual(403, maps:get(status, Wrong)),
        %% A deliberately forged Cookie header must not be combined with the jar.
        {Duplicate, _} = zev_test:request(Client, post, ~"/preferences", #{body => GoodBody,
            headers => Headers#{~"cookie" => ~"zev_dev_other=x"}}),
        ?assertEqual(403, maps:get(status, Duplicate))
    end).

raw_query_body_and_get_form_test() ->
    App = zev_web:compile([{post, ~"/echo", fun(#{request := Request}) ->
        zev_http:json(maps:with([body, query_string, headers], Request)) end},
        {get, ~"/search", fun(#{request := #{query_string := Query}}) -> zev_http:text(Query) end}]),
    Client = zev_test:new(App, ~"https://app.test"),
    {Echo, _} = zev_test:request(Client, post, ~"/echo?a=%", #{body => ~"%FF+bad",
        query_string => ~"q=override", headers => #{~"x-custom" => ~"unchanged"}}),
    ?assertEqual(#{~"body" => ~"%FF+bad", ~"query_string" => ~"q=override",
        ~"headers" => #{~"x-custom" => ~"unchanged"}}, json:decode(zev_test:body(Echo))),
    {Search, _} = zev_test:submit(Client, #{method => get, action => ~"/search?fixed=1",
        fields => #{~"hidden" => ~"&lt;"}}, #{~"q" => ~"Ada & Bob"}),
    ?assertEqual({ok, #{~"hidden" => ~"&lt;", ~"q" => ~"Ada & Bob"}},
        zev_query:parse(zev_test:body(Search))).

form_submission_line_endings_test() ->
    App = zev_web:compile([{post, ~"/echo", fun(#{request := #{body := Body}}) ->
        zev_http:text(Body) end}]),
    Client = zev_test:new(App, ~"https://app.test"),
    Form = zev_test:form(zev_http:html(~B"""
        <form action="/echo" method="post">
        <input type="hidden" name="hidden" value="a&#10;b&#13;c&#13;&#10;d">
        </form>
        """), ~"/echo"),
    {Response, _} = zev_test:submit(Client, Form, #{<<"line\nname">> => <<"x\ry\nz\r\nw">>}),
    ?assertEqual(~"hidden=a%0D%0Ab%0D%0Ac%0D%0Ad&line%0D%0Aname=x%0D%0Ay%0D%0Az%0D%0Aw",
        zev_test:body(Response)).

redirects_are_explicit_and_bounded_test() ->
    App = zev_web:compile([
        {post, ~"/begin", fun(_) -> zev_http:redirect(~"/next?ok=1") end},
        {get, ~"/next", fun(#{request := #{method := Method, query_string := Query}}) ->
            zev_http:text([Method, ~" ", Query]) end},
        {get, ~"/loop", fun(_) -> zev_http:redirect(~"/loop") end}]),
    Client = zev_test:new(App, ~"https://app.test"),
    {Redirect, Client1} = zev_test:request(Client, post, ~"/begin", #{}),
    ?assertEqual(303, maps:get(status, Redirect)),
    ?assertError({invalid_test_client, redirect_limit}, zev_test:follow(Client1, Redirect, 0)),
    {Final, Client2} = zev_test:follow(Client1, Redirect, 1),
    ?assertEqual(~"GET ok=1", zev_test:body(Final)),
    ?assertEqual({Final, Client2}, zev_test:follow(Client2, Final, 0)),
    {Loop, _} = zev_test:get(Client, ~"/loop"),
    ?assertError({invalid_test_client, redirect_limit}, zev_test:follow(Client, Loop, 2)),
    [?assertError({invalid_test_client, invalid_target},
        zev_test:follow(Client, zev_http:redirect(Target), 1)) || Target <- [
            ~"https://other.test/", ~"//other.test/", ~"next", ~"/next#fragment"]],
    [?assertError({invalid_test_client, redirect_replay_required},
        zev_test:follow(Client, zev_http:redirect(Status, ~"/next"), 1)) || Status <- [307, 308]],
    ?assertError({invalid_test_client, missing_redirect_location},
        zev_test:follow(Client, zev_http:response(302, #{}, <<>>), 1)),
    [?assertEqual(~"GET ok=1", zev_test:body(element(1,
        zev_test:follow(Client, zev_http:redirect(Status, ~"/next?ok=1"), 1)))) || Status <- [301, 302]].

cookie_scope_and_replacement_test() ->
    App = zev_web:compile([
        {get, ~"/set", fun(_) -> zev_http:cookie(~"session", ~"one",
            #{path => ~"/", secure => true}, zev_http:text(~"set")) end},
        {get, ~"/replace", fun(_) -> zev_http:cookie(~"session", ~"two",
            #{path => ~"/", secure => true}, zev_http:text(~"set")) end},
        {get, ~"/cookie", fun(#{request := #{headers := Headers}}) ->
            zev_http:text(maps:get(~"cookie", Headers, <<>>)) end},
        {get, ~"/path", fun(_) -> zev_http:cookie(~"other", ~"x",
            #{path => ~"/private"}, zev_http:text(~"set")) end},
        {get, ~"/unspecified", fun(_) -> zev_http:cookie(~"other", ~"x",
            #{}, zev_http:text(~"set")) end}]),
    Client = zev_test:new(App, ~"https://app.test"),
    {_, Client1} = zev_test:get(Client, ~"/set"),
    ?assertEqual(#{~"session" => ~"one"}, zev_test:cookies(Client1)),
    {_, Client2} = zev_test:get(Client1, ~"/replace"),
    ?assertEqual(#{~"session" => ~"two"}, zev_test:cookies(Client2)),
    {Seen, _} = zev_test:get(Client2, ~"/cookie"),
    ?assertEqual(~"session=two", zev_test:body(Seen)),
    {Override, _} = zev_test:request(Client2, get, ~"/cookie", #{headers => #{~"cookie" => ~"manual=x"}}),
    ?assertEqual(~"manual=x", zev_test:body(Override)),
    {_, HTTP} = zev_test:get(zev_test:new(App, ~"http://app.test"), ~"/set"),
    {NoSecure, _} = zev_test:get(HTTP, ~"/cookie"),
    ?assertEqual(<<>>, zev_test:body(NoSecure)),
    [?assertError({invalid_test_client, unsupported_cookie_path},
        zev_test:get(Client, Target)) || Target <- [~"/path", ~"/unspecified"]].

fixture_cleans_only_owned_resources_test() ->
    dependencies(),
    Self = self(),
    Result = zev_test:with_app(zev_test_client_app, #{}, fun(Client) ->
        {Response, _} = zev_test:get(Client, ~"/store"),
        Store = binary_to_term(zev_test:body(Response), [safe]),
        ?assert(is_process_alive(Store)),
        Store
    end),
    ?assertNot(is_process_alive(Result)),
    ?assertError(assertion_failed, zev_test:with_app(zev_test_client_app, #{}, fun(Client) ->
        {Response, _} = zev_test:get(Client, ~"/store"),
        Self ! {owned_store, binary_to_term(zev_test:body(Response), [safe])},
        error(assertion_failed)
    end)),
    receive {owned_store, FailedStore} -> ?assertNot(is_process_alive(FailedStore)) after 1000 -> error(no_store) end,
    {links, Before} = process_info(self(), links),
    ?assertError(broken_routes, zev_test:with_app(zev_test_client_broken_app, #{}, fun(_) -> error(not_called) end)),
    ?assertEqual({links, Before}, process_info(self(), links)),
    ?assertError({invalid_test_client, inherited_session_store},
        zev_test:with_app(zev_test_client_custom_app, #{}, fun(_) -> error(not_called) end)),
    {ok, CallerStore} = zev_session_memory:start_link(#{}),
    try
        Settings = #{sessions => #{origin => ~"https://app.test", namespace => ~"client_test",
            store => {zev_session_memory, CallerStore}}},
        Fail = fun(Client) ->
                {Response, _} = zev_test:get(Client, ~"/preferences"),
                ?assertEqual(200, maps:get(status, Response)),
                error(assertion_failed)
            end,
        ?assertError(assertion_failed, zev_test:with_app(zev_test_client_custom_app, Settings, Fail)),
        ?assert(is_process_alive(CallerStore)),
        ok = zev_test:with_app(zev_test_client_custom_app, #{sessions => false}, fun(_) -> ok end)
    after gen_server:stop(CallerStore) end.

fixture_preserves_memory_limits_test() ->
    dependencies(),
    Settings = #{sessions => #{origin => ~"https://app.test", namespace => ~"client_test",
        memory => #{max_sessions => 1}}},
    zev_test:with_app(zev_test_client_app, Settings, fun(Client) ->
        {First, _} = zev_test:get(Client, ~"/preferences"),
        ?assertEqual(200, maps:get(status, First)),
        {Second, _} = zev_test:get(Client, ~"/preferences"),
        ?assertEqual(503, maps:get(status, Second))
    end).

%% A test client sends what a browser would, so a configured default port
%% neither hides a 403 from the tests nor causes one.
default_port_origin_test() ->
    dependencies(),
    ?assertEqual(~"https://app.test", zev_test:origin(zev_test:new(fun(_) -> ok end, ~"https://app.test:443"))),
    ?assertEqual(~"http://localhost", zev_test:origin(zev_test:new(fun(_) -> ok end, ~"http://localhost:80"))),
    ?assertEqual(~"https://app.test:8443", zev_test:origin(zev_test:new(fun(_) -> ok end, ~"https://app.test:8443"))),
    Settings = #{sessions => #{origin => ~"https://app.test:443", namespace => ~"client_test"}},
    zev_test:with_app(zev_test_client_app, Settings, fun(Client0) ->
        ?assertEqual(~"https://app.test", zev_test:origin(Client0)),
        {First, Client} = zev_test:get(Client0, ~"/preferences"),
        Form = zev_test:form(First, ~"/preferences"),
        {Saved, _} = zev_test:submit(Client, Form, #{~"name" => ~"Ada"}),
        ?assertEqual(303, maps:get(status, Saved)),
        Post = fun(Origin) ->
            {Response, _} = zev_test:request(Client, post, ~"/preferences", #{
                headers => #{~"origin" => Origin, ~"content-type" => ~"application/x-www-form-urlencoded"},
                body => iolist_to_binary(uri_string:compose_query(maps:to_list((maps:get(fields, Form))#{~"name" => ~"Ada"})))}),
            maps:get(status, Response)
        end,
        ?assertEqual(303, Post(~"https://app.test")),
        ?assertEqual(403, Post(~"https://app.test:443")),
        ?assertEqual(403, Post(~"https://app.test:8443"))
    end).

fixture_rejects_registered_memory_store_test() ->
    Settings = #{sessions => #{origin => ~"https://app.test",
        memory => #{name => zev_test_forbidden_store}}},
    ?assertError({invalid_option, session_memory, options, {unknown_keys, [name]}},
        zev_test:with_app(zev_test_client_app, Settings, fun(_) -> error(not_called) end)),
    ?assertEqual(undefined, whereis(zev_test_forbidden_store)).

session_free_fixture_test() ->
    Result = zev_test:with_app(zev_test_hello_app, #{views => false, static => false}, fun(Client) ->
        {Response, _} = zev_test:get(Client, ~"/"),
        ?assertEqual(~"Hello from Erlang!", zev_test:body(Response)),
        done
    end),
    ?assertEqual(done, Result),
    ?assertError({invalid_test_client, invalid_handler_or_origin}, zev_test:new(fun(_) -> ok end, ~"https://app.test/")),
    ?assertError({invalid_test_client, invalid_handler_or_origin}, zev_test:new(not_a_handler, ~"https://app.test")),
    ?assertError({invalid_test_client, invalid_form},
        zev_test:submit(zev_test:new(fun(_) -> ok end, ~"https://app.test"),
            #{method => post, action => ~"/", fields => #{}}, #{~"name" => bad_value})).

dependencies() -> {ok, _} = application:ensure_all_started(crypto), ok.
