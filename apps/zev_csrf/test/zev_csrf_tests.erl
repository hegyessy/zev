-module(zev_csrf_tests).
-include_lib("eunit/include/eunit.hrl").

with_app(Test) -> with_store(#{}, Test).
with_store(Options, Test) -> with_store(Options, #{}, Test).
with_store(Options, Csrf, Test) ->
    {ok, Pid} = zev_session_memory:start_link(Options),
    Session = zev_session:middleware(#{store => {zev_session_memory, Pid},
        namespace => <<"test">>, origin => <<"https://app.test">>, errors => json}),
    Pipeline = fun(Handler) -> zev_http:pipeline([Session, zev_csrf:middleware(Csrf#{errors => json})], Handler) end,
    try Test(Pipeline) after gen_server:stop(Pid) end.
request(Method, Headers, Body) ->
    #{request => #{method => Method, headers => Headers, body => Body, query_string => <<>>}, state => #{}, params => #{}}.
boot(Pipeline) ->
    Handler = Pipeline(fun(Ctx) -> zev_http:text(maps:get(csrf, maps:get(state, Ctx))) end),
    #{body := Token, cookies := #{<<"__Host-zev_test">> := {Id, _}}} = Handler(request(<<"GET">>, #{}, <<>>)),
    {<<"__Host-zev_test=", Id/binary>>, Token}.
headers(Cookie, Token) -> #{<<"cookie">> => Cookie, <<"x-csrf-token">> => Token, <<"origin">> => <<"https://app.test">>}.

tokenless_reads_leave_room_for_first_form_test() ->
    with_store(#{max_sessions => 1}, fun(Pipeline) ->
        lists:foreach(fun({Method, Status}) ->
            Page = Pipeline(fun(#{state := #{csrf := Token}}) ->
                Body = case Method of ~"HEAD" -> Token; _ -> [~"no", [~" form"]] end,
                zev_http:text(Status, Body)
            end),
            Response = Page(request(Method, #{}, <<>>)),
            ?assertMatch(#{status := Status}, Response),
            ?assertEqual(#{}, maps:get(cookies, Response, #{}))
        end, [{~"GET", 404}, {~"GET", 200}, {~"HEAD", 200}]),
        boot(Pipeline)
    end).

rendered_token_and_explicit_ensure_test() -> with_app(fun(Pipeline) ->
    Page = Pipeline(fun(#{state := #{csrf := <<A:16/binary, B:24/binary, C/binary>>}}) ->
        Big = binary:copy(~"x", 8192),
        zev_http:html([<<Big/binary, A/binary>>, [B], <<C/binary, Big/binary>>])
    end),
    Header = Pipeline(fun(#{state := #{csrf := Token}}) ->
        zev_http:response(200, #{~"x-csrf-token" => Token}, <<>>)
    end),
    Explicit = Pipeline(fun(_) -> zev_session:ensure(zev_http:text(~"ok")) end),
    lists:foreach(fun({Handler, Method}) ->
        ?assertMatch(#{cookies := #{~"__Host-zev_test" := _}}, Handler(request(Method, #{}, <<>>)))
    end, [{Page, ~"GET"}, {Header, ~"GET"}, {Header, ~"HEAD"}, {Explicit, ~"GET"}])
end).

public_stream_outside_browser_needs_no_cookie_test() ->
    #{stream := #{authorize := Public}} = zev_sse:response([public], fun() -> close end),
    ?assert(Public()).

fresh_stream_requires_session_test() -> with_app(fun(Pipeline) ->
    Stream = fun(_) -> zev_sse:response([public], fun() -> close end) end,
    New = Pipeline(Stream),
    Req = request(~"GET", #{}, <<>>),
    #{stream := #{authorize := Denied}} = New(Req),
    ?assertNot(Denied()),
    Start = Pipeline(fun(Ctx) -> zev_session:ensure(Stream(Ctx)) end),
    #{stream := #{authorize := Allowed}} = Start(Req),
    ?assert(Allowed()),
    Restricted = Pipeline(fun(_) ->
        zev_session:ensure(zev_sse:response([private], fun() -> close end,
            #{authorize => fun() -> false end}))
    end),
    #{stream := #{authorize := Refused}} = Restricted(Req),
    ?assertNot(Refused())
end).

first_error_page_has_usable_csrf_token_test() -> with_app(fun(Pipeline) ->
    Form = Pipeline(fun(#{state := #{csrf := Token}}) -> zev_http:text(422, Token) end),
    #{status := 422, body := Token, cookies := #{<<"__Host-zev_test">> := {Id, _}}} =
        Form(request(<<"GET">>, #{}, <<>>)),
    Submit = Pipeline(fun(_) -> zev_http:text(<<"accepted">>) end),
    ?assertMatch(#{status := 200}, Submit(request(<<"POST">>,
        headers(<<"__Host-zev_test=", Id/binary>>, Token), <<>>)))
end).

missing_session_diagnostic_test() ->
    Middleware = zev_csrf:middleware(),
    ?assertError(session_middleware_required,
        Middleware(request(<<"GET">>, #{}, <<>>), fun(_) -> error(must_not_run) end)),
    ?assertError({invalid_option, csrf, origins, expected_origin_list},
        zev_csrf:middleware(#{origins => [<<"https://example.test/path">>]})).

unsafe_methods_and_body_test() -> with_app(fun(Pipeline) ->
    {Cookie, Token} = boot(Pipeline),
    Handler = Pipeline(fun(#{request := #{body := Body}}) -> zev_http:text(Body) end),
    [begin
        ?assertMatch(#{status := 200, body := <<"{\"hello\":true}">>},
            Handler(request(Method, (headers(Cookie, Token))#{<<"content-type">> => <<"application/json">>}, <<"{\"hello\":true}">>))),
        ?assertMatch(#{status := 403}, Handler(request(Method,
            (headers(Cookie, <<"bad">>))#{<<"authorization">> => <<"Bearer something">>}, <<>>)))
    end || Method <- [<<"POST">>, <<"PUT">>, <<"PATCH">>, <<"DELETE">>, <<"CUSTOM">>]],
    ?assertMatch(#{status := 403}, Handler(request(<<"POST">>, headers(<<>>, Token), <<>>)))
end).

forms_and_ambiguity_test() -> with_app(fun(Pipeline) ->
    {Cookie, Token} = boot(Pipeline),
    Headers = maps:remove(<<"x-csrf-token">>, (headers(Cookie, Token))#{<<"content-type">> => <<"application/x-www-form-urlencoded">>}),
    Body = <<"csrf=", Token/binary, "&team=Design">>,
    Handler = Pipeline(fun(#{state := #{form := Fields}}) ->
        ?assertEqual(#{<<"team">> => <<"Design">>}, Fields), zev_http:text(<<"saved">>) end),
    ?assertMatch(#{status := 200}, Handler(request(<<"POST">>, Headers, Body))),
    ?assertMatch(#{status := 403}, Handler(request(<<"POST">>, Headers#{<<"x-csrf-token">> => Token}, Body))),
    ?assertMatch(#{status := 400}, Handler(request(<<"POST">>, Headers, <<Body/binary, "&csrf=", Token/binary>>))),
    ?assertMatch(#{status := 413}, Handler(request(<<"POST">>, Headers, binary:copy(<<"x">>, 65537)))),
    ?assertMatch(#{status := 403}, Handler((request(<<"POST">>, Headers, <<>>))#{request =>
        #{method => <<"POST">>, headers => Headers, body => <<>>, query_string => <<"csrf=", Token/binary>>}}))
end).

%% Cowboy passes header bytes through unchanged, so a client with a live
%% session can send a content type that is not UTF-8. It never names a form.
content_type_bytes_test() -> with_app(fun(Pipeline) ->
    {Cookie, Token} = boot(Pipeline),
    Handler = Pipeline(fun(#{state := State}) ->
        zev_http:text(case State of #{form := #{<<"team">> := Team}} -> Team; _ -> <<"no form">> end)
    end),
    Body = <<"csrf=", Token/binary, "&team=Design">>,
    Form = <<"application/x-www-form-urlencoded">>,
    NoToken = maps:remove(<<"x-csrf-token">>, headers(Cookie, Token)),
    Plain = Handler(request(<<"POST">>, NoToken#{<<"content-type">> => <<"text/plain">>}, Body)),
    ?assertMatch(#{status := 403}, Plain),
    lists:foreach(fun(ContentType) ->
        Headers = NoToken#{<<"content-type">> => ContentType},
        %% The body is not read as a form, so no token was submitted: the
        %% same refusal as any other content type without a header token.
        ?assertEqual({ContentType, Plain}, {ContentType, Handler(request(<<"POST">>, Headers, Body))}),
        ?assertMatch(#{status := 403},
            Handler(request(<<"POST">>, Headers#{<<"x-csrf-token">> => <<"bad">>}, Body))),
        %% A header token still proves the request, as for any other content
        %% type. The handler's own parser decides what to do with the body.
        ?assertMatch(#{status := 200, body := <<"no form">>},
            Handler(request(<<"POST">>, Headers#{<<"x-csrf-token">> => Token}, Body)))
    end, [<<255, Form/binary>>, <<Form/binary, 255>>, <<255>>, <<192, 128, Form/binary>>,
          <<Form/binary, 226, 130>>, <<Form/binary, 255, "; charset=utf-8">>]),
    %% Case and surrounding spaces/tabs still name a form.
    ?assertMatch(#{status := 200, body := <<"Design">>}, Handler(request(<<"POST">>,
        NoToken#{<<"content-type">> => <<" \tApplication/X-WWW-Form-URLEncoded\t ; charset=utf-8">>}, Body)))
end).

origin_policy_test() -> with_app(fun(Pipeline) ->
    {Cookie, Token} = boot(Pipeline),
    Handler = Pipeline(fun(_) -> zev_http:text(<<"ok">>) end),
    H = headers(Cookie, Token),
    lists:foreach(fun(Origin) ->
        Bad = H#{<<"origin">> => Origin, <<"host">> => <<"app.test">>,
            <<"x-forwarded-host">> => <<"app.test">>, <<"referer">> => <<"https://app.test/form">>},
        ?assertMatch(#{status := 403}, Handler(request(<<"POST">>, Bad, <<>>)))
    end, [<<"null">>, <<"https://evil.test">>, <<"https://other.app.test">>,
        <<"https://app.test:444">>, <<"https://app.test/">>, <<"https://app.test https://evil.test">>]),
    NoOrigin = maps:remove(<<"origin">>, H),
    ?assertMatch(#{status := 403}, Handler(request(<<"POST">>, NoOrigin, <<>>))),
    ?assertMatch(#{status := 200}, Handler(request(<<"POST">>, NoOrigin#{<<"referer">> => <<"https://app.test/form?q=x">>}, <<>>))),
    ?assertMatch(#{status := 403}, Handler(request(<<"POST">>, NoOrigin#{<<"referer">> => <<"https://app.test@evil.test/form">>}, <<>>)))
end).

%% An operator may write the default port; a browser never sends it. Both
%% spellings configure one origin. Any other port remains a different origin.
default_port_origin_test_() ->
    [?_test(begin
        {ok, Pid} = zev_session_memory:start_link(#{}),
        try
            Session = zev_session:middleware(Options#{store => {zev_session_memory, Pid},
                namespace => ~"test", errors => json}),
            Pipeline = fun(Handler) -> zev_http:pipeline([Session,
                zev_csrf:middleware(#{origins => [~"https://spa.test:443", ~"https://admin.test:8443"],
                    errors => json})], Handler) end,
            Read = Pipeline(fun(Ctx) -> zev_http:text(maps:get(csrf, maps:get(state, Ctx))) end),
            #{body := Token, cookies := Cookies} = Read(request(~"GET", #{}, <<>>)),
            [{Name, {Id, _}}] = maps:to_list(Cookies),
            H = #{~"cookie" => <<Name/binary, "=", Id/binary>>, ~"x-csrf-token" => Token},
            Post = fun(Headers) ->
                maps:get(status, Read(request(~"POST", maps:merge(H, Headers), <<>>)))
            end,
            [?assertEqual({Origin, 200}, {Origin, Post(#{~"origin" => Origin})}) ||
                Origin <- [Sent, ~"https://spa.test", ~"https://admin.test:8443"]],
            ?assertEqual(200, Post(#{~"referer" => <<Sent/binary, "/form?q=x">>})),
            [?assertEqual({Origin, 403}, {Origin, Post(#{~"origin" => Origin})}) ||
                Origin <- [Configured, ~"https://spa.test:443", ~"https://admin.test",
                    ~"https://admin.test:443", <<Sent/binary, ":8443">>]],
            ?assertEqual(403, Post(#{~"referer" => <<Configured/binary, "/form">>}))
        after gen_server:stop(Pid) end
    end) || {#{origin := Configured} = Options, Sent} <- [
        {#{origin => ~"https://app.test:443"}, ~"https://app.test"},
        {#{origin => ~"http://localhost:80", development_http => true}, ~"http://localhost"}]].

cross_session_and_rotation_test() -> with_app(fun(Pipeline) ->
    {Cookie, Token} = boot(Pipeline), {OtherCookie, OtherToken} = boot(Pipeline),
    Read = Pipeline(fun(Ctx) -> zev_http:text(maps:get(csrf, maps:get(state, Ctx))) end),
    ?assertMatch(#{body := Token}, Read(request(<<"GET">>, #{<<"cookie">> => Cookie}, <<>>))),
    ?assertMatch(#{status := 403}, Read(request(<<"POST">>, headers(OtherCookie, Token), <<>>))),
    ?assertMatch(#{status := 403}, Read(request(<<"POST">>, headers(Cookie, OtherToken), <<>>))),
    Renew = Pipeline(fun(_) -> zev_session:renew(#{user => ada}, zev_http:redirect(<<"/">>)) end),
    #{cookies := #{<<"__Host-zev_test">> := {NewId, _}}} = Renew(request(<<"POST">>, headers(Cookie, Token), <<>>)),
    ?assertMatch(#{status := 403}, Read(request(<<"POST">>, headers(Cookie, Token), <<>>))),
    NewCookie = <<"__Host-zev_test=", NewId/binary>>,
    ?assertMatch(#{status := 403}, Read(request(<<"POST">>, headers(NewCookie, Token), <<>>))),
    #{body := NewToken} = Read(request(<<"GET">>, #{<<"cookie">> => NewCookie}, <<>>)),
    ?assertNotEqual(Token, NewToken),
    ?assertMatch(#{status := 200}, Read(request(<<"POST">>, headers(NewCookie, NewToken), <<>>)))
end).

view_integration_test() -> with_app(fun(Pipeline) ->
    Handler = Pipeline(zev_view:page(zev_csrf_page_fixture)),
    Response = Handler(request(<<"GET">>, #{}, <<>>)),
    ?assertNot(maps:is_key(zev_session, Response)),
    #{cookies := #{<<"__Host-zev_test">> := {Id, _}}} = Response,
    Cookie = <<"__Host-zev_test=", Id/binary>>,
    FailedCtx = (request(<<"GET">>, #{<<"cookie">> => Cookie}, <<>>))#{state => #{fail_render => true}},
    ?assertError(render_failed, Handler(FailedCtx)),
    Reader = Pipeline(fun(Ctx) -> ?assertEqual(design, zev_session:get(team, Ctx)), zev_http:text(<<>>)
    end),
    Reader(request(<<"GET">>, #{<<"cookie">> => Cookie}, <<>>))
end).

configured_form_test() ->
    ?assertError({invalid_option, csrf, form, reserved_csrf_field},
        zev_csrf:middleware(#{form => #{list_fields => [~"csrf"]}})),
    ?assertError({invalid_option, form, max_fields, _},
        zev_csrf:middleware(#{form => #{max_fields => -1}})),
    Large = binary:copy(~"x", 66000),
    Many = iolist_to_binary(lists:join(~"&", [[integer_to_binary(N), ~"=x"] || N <- lists:seq(1, 130)])),
    Run = fun(Opts, BigStatus, ManyStatus) ->
        with_store(#{}, Opts, fun(Pipeline) ->
            {Cookie, Token} = boot(Pipeline),
            Handler = Pipeline(fun(#{state := #{form := Form}}) ->
                false = maps:is_key(~"csrf", Form),
                zev_http:text(maps:get(~"tags", Form, ~"ok"))
            end),
            H = (headers(Cookie, Token))#{~"content-type" => ~"application/x-www-form-urlencoded"},
            Post = fun(Headers, Body) -> Handler(request(~"POST", Headers, Body)) end,
            ?assertMatch(#{status := BigStatus}, Post(H, <<"text=", Large/binary>>)),
            ?assertMatch(#{status := ManyStatus}, Post(H, Many)),
            ?assertMatch(#{status := 403}, Post(H, <<"csrf=", Token/binary>>)),
            ?assertMatch(#{status := 403}, Post(maps:remove(~"origin", H), Many)),
            Field = maps:remove(~"x-csrf-token", H),
            ?assertMatch(#{status := 400},
                Post(Field, <<"csrf=", Token/binary, "&%63srf=", Token/binary>>)),
            case Opts of
                #{form := _} ->
                    #{status := 200, body := Body} = Post(Field, <<"tags=a&tags=b&csrf=", Token/binary>>),
                    ?assertEqual(~"ab", iolist_to_binary(Body)),
                    ?assertMatch(#{status := 400}, Post(H, <<Many/binary, "&more=y">>)),
                    ?assertMatch(#{status := 413}, Post(H, <<"text=", Large/binary, "y">>));
                _ -> ?assertMatch(#{status := 400}, Post(H, ~"tags=a&tags=b"))
            end
        end)
    end,
    Run(#{}, 413, 400),
    Run(#{form => #{list_fields => [~"tags"], max_fields => 130, max_bytes => 66005}}, 200, 200).
