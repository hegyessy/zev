-module(zev_passkey_tests).
-include_lib("eunit/include/eunit.hrl").

-define(ORIGIN, ~"https://app.test").

%% A session pipeline at Origin, and a client that carries its cookie along.
with_site(Origin, Test) ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    Session = zev_session:middleware(#{store => {zev_session_memory, Pid}, namespace => ~"test",
        origin => Origin, development_http => binary:match(Origin, ~"http://") =:= {0, 7}, errors => json}),
    try Test(fun(Cookie, Handler) ->
        Headers = case Cookie of none -> #{}; _ -> #{~"cookie" => Cookie} end,
        Ctx = #{request => #{method => ~"GET", headers => Headers, body => <<>>, query_string => <<>>},
                state => #{}, params => #{}},
        Response = (zev_http:pipeline([Session], Handler))(Ctx),
        case maps:get(cookies, Response, #{}) of
            #{~"__Host-zev_test" := {Id, _}} -> {Response, <<"__Host-zev_test=", Id/binary>>};
            #{~"zev_dev_test" := {Id, _}} -> {Response, <<"zev_dev_test=", Id/binary>>};
            _ -> {Response, Cookie}
        end
    end) after gen_server:stop(Pid) end.

%% Shows a page with a new ceremony; returns its challenge as the device sees it.
show(Request, Cookie, UserId) ->
    {#{body := Challenge}, Next} = Request(Cookie, fun(_) ->
        Ceremony = case UserId of sign_in -> zev_passkey:start(); _ -> zev_passkey:start(UserId) end,
        #{challenge := Challenge} = Ceremony,
        zev_passkey:keep(Ceremony, zev_http:text(Challenge))
    end),
    {#{origin => ?ORIGIN, challenge => Challenge}, Next}.

ask(Request, Cookie, Fun) ->
    Self = self(),
    {_, Next} = Request(Cookie, fun(Ctx) -> Self ! {answer, Fun(Ctx)}, zev_http:text(~"") end),
    receive {answer, Answer} -> {Answer, Next} end.

journey_test() -> with_site(?ORIGIN, fun(Request) ->
    Device = zev_webauthn_test:new(es256),
    {Create, C1} = show(Request, none, ~"user-1"),
    Created = zev_webauthn_test:create(Device, Create, #{}),
    {Registered, C2} = ask(Request, C1, fun(Ctx) -> zev_passkey:register(Created, Ctx) end),
    ?assertMatch({ok, #{id := _, public_key := _, sign_count := 0}, ~"user-1"}, Registered),
    {ok, Passkey, _} = Registered,
    {{error, expired}, _} = ask(Request, C2, fun(Ctx) -> zev_passkey:register(Created, Ctx) end),

    {Get, C3} = show(Request, C2, sign_in),
    Signed = zev_webauthn_test:get(Device, Get, #{count => 1}),
    ?assertEqual({ok, maps:get(id, Passkey)}, zev_passkey:credential_id(Signed)),
    {Result, C4} = ask(Request, C3, fun(Ctx) -> zev_passkey:authenticate(Signed, Passkey, Ctx) end),
    ?assertEqual({ok, 1}, Result),
    {{error, expired}, _} = ask(Request, C4, fun(Ctx) -> zev_passkey:authenticate(Signed, Passkey, Ctx) end),

    %% An answer made for an earlier page's challenge is refused.
    {_, C5} = show(Request, C4, sign_in),
    {Stale, _} = ask(Request, C5, fun(Ctx) -> zev_passkey:authenticate(Signed, Passkey, Ctx) end),
    ?assertEqual({error, challenge}, Stale),
    %% So is one from another browser session, which has no ceremony at all.
    {Elsewhere, _} = ask(Request, none, fun(Ctx) -> zev_passkey:authenticate(Signed, Passkey, Ctx) end),
    ?assertEqual({error, expired}, Elsewhere)
end).

purpose_and_failed_attempt_test() -> with_site(?ORIGIN, fun(Request) ->
    Device = zev_webauthn_test:new(es256),
    {Get, Cookie} = show(Request, none, sign_in),
    Created = zev_webauthn_test:create(Device, Get, #{}),
    {{error, expired}, _} = ask(Request, Cookie, fun(Ctx) -> zev_passkey:register(Created, Ctx) end),
    {Create, Next} = show(Request, Cookie, ~"user"),
    Valid = zev_webauthn_test:create(Device, Create, #{}),
    {{error, invalid}, _} = ask(Request, Next, fun(Ctx) -> zev_passkey:register(~"bad", Ctx) end),
    {{error, expired}, _} = ask(Request, Next, fun(Ctx) -> zev_passkey:register(Valid, Ctx) end)
end).

expiry_test() -> with_site(?ORIGIN, fun(Request) ->
    Device = zev_webauthn_test:new(eddsa),
    Old = maps:put(issued, erlang:system_time(second) - 601, zev_passkey:start(~"user-1")),
    {_, Cookie} = Request(none, fun(_) -> zev_passkey:keep(Old, zev_http:text(~"")) end),
    Created = zev_webauthn_test:create(Device, #{origin => ?ORIGIN, challenge => maps:get(challenge, Old)}, #{}),
    {Late, _} = ask(Request, Cookie, fun(Ctx) -> zev_passkey:register(Created, Ctx) end),
    ?assertEqual({error, expired}, Late),
    {Garbage, _} = ask(Request, Cookie, fun(Ctx) -> zev_passkey:register(~"not json", Ctx) end),
    ?assertEqual({error, expired}, Garbage)
end).

markup_test() -> with_site(?ORIGIN, fun(Request) ->
    {{Create, Get}, _} = ask(Request, none, fun(Ctx) ->
        Ceremony = zev_passkey:start(~"user-1"),
        Form = zev_html:element(form, #{method => ~"post"}, ~"inside"),
        {zev_html:render(zev_passkey:create(Ceremony, Ctx,
            #{site => ~"Example", name => ~"A \"quoted\" <name>", exclude => [~"abc"],
              attributes => #{id => ~"new"}}, Form)),
         zev_html:render(zev_passkey:get(zev_passkey:start(), Ctx, Form))}
    end),
    CreateHtml = iolist_to_binary(Create),
    ?assertMatch(<<"<pass-key id=\"new\" mode=\"create\" options=\"", _/binary>>, CreateHtml),
    ?assertNotEqual(nomatch, binary:match(CreateHtml, ~"<form method=\"post\">inside</form></pass-key>")),
    %% The options survive attribute escaping and name this site.
    [_, Escaped | _] = binary:split(CreateHtml, [~"options=\"", ~"\"><form"], [global]),
    Options = json:decode(unescape(Escaped)),
    ?assertMatch(#{~"rp" := #{~"id" := ~"app.test", ~"name" := ~"Example"},
        ~"user" := #{~"name" := ~"A \"quoted\" <name>"},
        ~"excludeCredentials" := [#{~"id" := ~"abc"}],
        ~"authenticatorSelection" := #{~"userVerification" := ~"required", ~"residentKey" := ~"required"}}, Options),
    ?assertEqual(nomatch, binary:match(Escaped, [~"<", ~"\""])),
    ?assertMatch(<<"<pass-key mode=\"get\" options=\"", _/binary>>, iolist_to_binary(Get))
end).

unescape(Text) ->
    lists:foldl(fun({From, To}, Acc) -> binary:replace(Acc, From, To, [global]) end, Text,
        [{~"&quot;", ~"\""}, {~"&#34;", ~"\""}, {~"&lt;", ~"<"}, {~"&gt;", ~">"}, {~"&#39;", ~"'"}, {~"&amp;", ~"&"}]).

availability_test() ->
    Available = fun(Origin) ->
        with_site(Origin, fun(Request) ->
            {Answer, _} = ask(Request, none, fun zev_passkey:available/1), Answer
        end)
    end,
    ?assert(Available(~"https://app.test")),
    ?assert(Available(~"http://localhost:4000")),
    ?assertNot(Available(~"http://127.0.0.1:4000")),
    ?assertNot(Available(~"https://203.0.113.7")),
    with_site(~"http://127.0.0.1:4000", fun(Request) ->
        {Refused, _} = ask(Request, none, fun(Ctx) ->
            {zev_passkey:register(~"{}", Ctx),
             catch zev_passkey:get(zev_passkey:start(), Ctx, [])}
        end),
        ?assertMatch({{error, unavailable}, {'EXIT', {{passkeys_unavailable, ~"http://127.0.0.1:4000"}, _}}}, Refused)
    end),
    ?assertError(session_middleware_required, zev_passkey:available(#{})),
    ?assertError({invalid_option, passkey, user_id, expected_1_to_64_bytes}, zev_passkey:start(<<>>)),
    ?assertError({invalid_option, passkey, user_id, expected_1_to_64_bytes}, zev_passkey:start(binary:copy(~"x", 65))).

invalid_creation_test() ->
    Registration = zev_passkey:start(~"id"),
    ?assertError({invalid_option, passkey, ceremony, expected_registration},
        zev_passkey:create(zev_passkey:start(), #{}, #{}, [])),
    ?assertError({invalid_option, passkey, site, required}, zev_passkey:create(Registration, #{}, #{}, [])),
    ?assertError({invalid_option, passkey, name, required},
        zev_passkey:create(Registration, #{}, #{site => ~"Site"}, [])).

assets_test() ->
    #{~"pass-key.js" := Script} = zev_passkey:assets(),
    ?assertNotEqual(nomatch, binary:match(Script, ~"customElements.define(\"pass-key\"")).
