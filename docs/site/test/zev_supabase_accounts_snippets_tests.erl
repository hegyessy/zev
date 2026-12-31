-module(zev_supabase_accounts_snippets_tests).
-include_lib("eunit/include/eunit.hrl").
-export([provider_auth/0]).

%% The generated pages and templates are the implementation under test.
provider_auth() -> get(snippet_provider_auth) =:= true.

account_pages_test() -> with_snippets(fun(View) ->
    put(snippet_provider_auth, true),
    Table = ets:new(account_pages_provider, [public]),
    try zev_supabase_web_test_tls:with_server(fun(Request) -> provider(Table, Request) end, fun(Client) ->
        {ok, Authority} = zev_supabase_sessions:start_link(#{client => Client, name => snippets_authority}),
        {ok, Store} = zev_session_memory:start_link(#{}),
        Connection = zev_supabase_web:new(#{client => Client, authority => snippets_authority,
            callback_url => ~"https://app.test/auth/callback"}),
        Run = fun(Path, Method, Cookie, Body, Query) -> run(Store, Connection, View, Path, Method, Cookie, Body, Query) end,
        try
            Form = Run(~"/register", get, <<>>, <<>>, <<>>),
            ?assertEqual(200, maps:get(status, Form)), secure(Form),
            Cookie = cookie(Form), Csrf = csrf(Form),
            Invalid = Run(~"/register", post, Cookie, registration(Csrf, ~"short"), <<>>),
            ?assertEqual(422, maps:get(status, Invalid)),
            ?assertEqual([], ets:lookup(Table, ~"signup.code")),
            ?assertEqual(nomatch, binary:match(body(Invalid), ~"value=\"short\"")),
            BadEmail = binary:replace(registration(Csrf, password()), ~"alice%40example.test", ~"invalid-email"),
            ?assertEqual(422, maps:get(status, Run(~"/register", post, Cookie, BadEmail, <<>>))),
            ?assertEqual([], ets:lookup(Table, ~"signup.code")),
            CsrfDenied = Run(~"/register", post, Cookie, registration(~"invalid", password()), <<>>),
            ?assertEqual(403, maps:get(status, CsrfDenied)),
            ?assertEqual([], ets:lookup(Table, ~"signup.code")),
            Signup = Run(~"/register", post, Cookie, registration(Csrf, password()), <<>>),
            ?assertEqual(200, maps:get(status, Signup)), secure(Signup),
            ?assertNotEqual(Cookie, cookie(Signup)),
            ?assertNotEqual(nomatch, binary:match(body(Signup), ~"If registration can proceed")),
            FlowCookie = cookie(Signup),
            NewRequest = Run(~"/register", get, FlowCookie, <<>>, <<>>),
            ?assertNotEqual(Csrf, csrf(NewRequest)),
            assert_redirect(Run(~"/auth/callback", get, <<>>, <<>>, ~"code=signup.code"), ~"/login"),
            assert_redirect(Run(~"/auth/callback", get, FlowCookie, <<>>, ~"code="), ~"/login"),
            assert_redirect(Run(~"/auth/callback", get, FlowCookie, <<>>, ~"code=signup.code&next=/evil"), ~"/login"),
            assert_redirect(Run(~"/auth/callback", get, FlowCookie, <<>>, ~"code=signup.code&code=other"), ~"/login"),
            Confirm = Run(~"/auth/callback", get, FlowCookie, <<>>, ~"code=signup.code"),
            assert_redirect(Confirm, ~"/todos"),
            ?assertNotEqual(FlowCookie, cookie(Confirm)),
            assert_redirect(Run(~"/auth/callback", get, cookie(Confirm), <<>>, ~"code=signup.code"), ~"/login"),
            assert_redirect(Run(~"/reset-password", get, cookie(Confirm), <<>>, <<>>), ~"/forgot-password"),
            RecoveryForm = Run(~"/forgot-password", get, cookie(Confirm), <<>>, <<>>),
            RecoveryBody = <<"csrf=", (csrf(RecoveryForm))/binary, "&email=alice%40example.test">>,
            Recover = Run(~"/forgot-password", post, cookie(Confirm), RecoveryBody, <<>>),
            ?assertEqual(200, maps:get(status, Recover)), secure(Recover),
            Recovery = Run(~"/auth/callback", get, cookie(Recover), <<>>, ~"code=recovery.code"),
            assert_redirect(Recovery, ~"/reset-password"),
            ResetForm = Run(~"/reset-password", get, cookie(Recovery), <<>>, <<>>),
            ?assertEqual(200, maps:get(status, ResetForm)),
            ?assertEqual(nomatch, binary:match(body(ResetForm), ~"name=\"email\"")),
            Reset = Run(~"/reset-password", post, cookie(Recovery), registration(csrf(ResetForm), password()), <<>>),
            assert_redirect(Reset, ~"/login"),
            ?assertEqual([{password, password()}], ets:lookup(Table, password)),
            ?assertMatch(#{~"__Host-zev_snippets" := {<<>>, #{max_age := 0}}}, maps:get(cookies, Reset)),
            assert_redirect(Run(~"/reset-password", get, cookie(Recovery), <<>>, <<>>), ~"/forgot-password")
        after gen_server:stop(Store), gen_server:stop(Authority) end
    end)
    after ets:delete(Table) end
end).

enumeration_and_local_mode_test() -> with_snippets(fun(View) ->
    put(snippet_provider_auth, true),
    Table = ets:new(account_pages_provider, [public]),
    try zev_supabase_web_test_tls:with_server(fun(Request) -> provider(Table, Request) end, fun(Client) ->
        {ok, Authority} = zev_supabase_sessions:start_link(#{client => Client, name => snippets_authority}),
        {ok, Store} = zev_session_memory:start_link(#{}),
        Connection = zev_supabase_web:new(#{client => Client, authority => snippets_authority,
            callback_url => ~"https://app.test/auth/callback"}),
        try
            [begin
                Form = run(Store, Connection, View, Path, get, <<>>, <<>>, <<>>),
                Accepted = run(Store, Connection, View, Path, post, cookie(Form), registration(csrf(Form), password()), <<>>),
                NextForm = run(Store, Connection, View, Path, get, <<>>, <<>>, <<>>),
                ets:insert(Table, {rejection_status, 400}),
                Rejected = run(Store, Connection, View, Path, post, cookie(NextForm), registration(csrf(NextForm), password()), <<>>),
                ?assertEqual(200, maps:get(status, Accepted)),
                ?assertEqual(200, maps:get(status, Rejected)),
                ?assertEqual(message(body(Accepted)), message(body(Rejected))),
                [?assertEqual(nomatch, binary:match(body(Ack), ~"<form")) || Ack <- [Accepted, Rejected]],
                [?assertNotEqual(nomatch, binary:match(body(Ack), ~"Start a new request")) || Ack <- [Accepted, Rejected]],
                ?assertNotEqual(cookie(Form), cookie(Accepted)),
                ?assertNotEqual(cookie(NextForm), cookie(Rejected)),
                ?assertEqual(nomatch, binary:match(body(Rejected), password())),
                ets:insert(Table, {rejection_status, 503}),
                OutageForm = run(Store, Connection, View, Path, get, <<>>, <<>>, <<>>),
                Outage = run(Store, Connection, View, Path, post, cookie(OutageForm), registration(csrf(OutageForm), password()), <<>>),
                ?assertEqual(503, maps:get(status, Outage)), secure(Outage),
                ets:delete(Table, rejection_status)
            end || Path <- [~"/register", ~"/forgot-password"]],
            put(snippet_provider_auth, false),
            ?assertEqual(404, maps:get(status, run(Store, Connection, View, ~"/register", get, <<>>, <<>>, <<>>))),
            LocalClient = zev_supabase:new(#{url => ~"https://localhost:1", key => ~"sb_secret_synthetic"}),
            Local = zev_supabase_web:new(#{client => LocalClient, verify => fun(_, _) -> error end}),
            Login = run(Store, Local, View, ~"/login", get, <<>>, <<>>, <<>>),
            ?assertEqual(nomatch, binary:match(body(Login), ~"/register")),
            ?assertEqual(nomatch, binary:match(body(Login), ~"/forgot-password")),
            FailedLogin = run(Store, Local, View, ~"/login", post, cookie(Login), registration(csrf(Login), password()), <<>>),
            ?assertEqual(422, maps:get(status, FailedLogin)),
            ?assertEqual(nomatch, binary:match(body(FailedLogin), ~"/register")),
            LocalOutage = zev_supabase_web:new(#{client => LocalClient, verify => fun(_, _) -> {error, unavailable} end}),
            OutageLogin = run(Store, LocalOutage, View, ~"/login", post, cookie(Login), registration(csrf(Login), password()), <<>>),
            ?assertEqual(503, maps:get(status, OutageLogin)),
            ?assertEqual(nomatch, binary:match(body(OutageLogin), ~"/register")),
            ?assertEqual(nomatch, binary:match(body(OutageLogin), ~"/forgot-password"))
        after gen_server:stop(Store), gen_server:stop(Authority) end
    end)
    after ets:delete(Table) end
end).

password_size_boundary_test() -> with_snippets(fun(View) ->
    put(snippet_provider_auth, true),
    Table = ets:new(account_password_bounds, [public]),
    try zev_supabase_web_test_tls:with_server(fun(Request) -> provider(Table, Request) end, fun(Client) ->
        {ok, Authority} = zev_supabase_sessions:start_link(#{client => Client, name => snippets_authority}),
        {ok, Store} = zev_session_memory:start_link(#{}),
        Connection = zev_supabase_web:new(#{client => Client, authority => snippets_authority,
            callback_url => ~"https://app.test/auth/callback"}),
        try
            [begin
                Form = run(Store, Connection, View, ~"/register", get, <<>>, <<>>, <<>>),
                Result = run(Store, Connection, View, ~"/register", post, cookie(Form),
                    registration(csrf(Form), Password), <<>>),
                ?assertEqual(422, maps:get(status, Result)),
                ?assertEqual([], ets:lookup(Table, ~"signup.code")),
                ?assertNotEqual(nomatch, binary:match(body(Result), ~"72 UTF-8 bytes"))
            end || Password <- [binary:copy(~"a", 73), binary:copy(~"🐺", 19)]],
            [begin
                Form = run(Store, Connection, View, ~"/register", get, <<>>, <<>>, <<>>),
                Result = run(Store, Connection, View, ~"/register", post, cookie(Form),
                    registration(csrf(Form), Password), <<>>),
                ?assertEqual(200, maps:get(status, Result)),
                ?assertNotEqual([], ets:lookup(Table, ~"signup.code"))
            end || Password <- [binary:copy(~"a", 72), binary:copy(~"🐺", 18)]]
        after gen_server:stop(Store), gen_server:stop(Authority) end
    end)
    after ets:delete(Table) end
end).

provider(Table, <<"POST /auth/v1/signup?", _/binary>> = Request) -> maybe_reject(Table, Request);
provider(Table, <<"POST /auth/v1/recover?", _/binary>> = Request) -> maybe_reject(Table, Request);
provider(Table, Request) -> zev_supabase_web_onboarding_tests:provider(Table, Request).
maybe_reject(Table, Request) ->
    case ets:lookup(Table, rejection_status) of
        [{rejection_status, Status}] -> zev_supabase_web_test_tls:reply(Status, #{});
        [] -> zev_supabase_web_onboarding_tests:provider(Table, Request)
    end.

run(Store, Connection, View, Path, Method, Cookie, Body, Query) ->
    Browser = zev_browser:context(account_snippets, #{store => {zev_session_memory, Store}, namespace => ~"snippets", origin => ~"https://app.test"}),
    Module = case Path of ~"/login" -> zev_account_fixture_login_page; _ -> zev_account_fixture_accounts_page end,
    Handler = zev_view:page(Module),
    Headers = #{~"cookie" => Cookie, ~"origin" => ~"https://app.test", ~"content-type" => ~"application/x-www-form-urlencoded"},
    Ctx = #{request => #{method => case Method of get -> ~"GET"; post -> ~"POST" end,
        path => Path, headers => Headers, body => Body, query_string => Query}, state => #{}},
    (zev_http:pipeline([Browser, zev_supabase_web:middleware(Connection), zev_view:middleware(View), zev:browser()], Handler))(Ctx).

body(Response) -> iolist_to_binary(maps:get(body, Response)).
csrf(Response) ->
    {match, [Token]} = re:run(body(Response), ~S/name="csrf" value="([^"]+)"/, [{capture, [1], binary}]), Token.
cookie(#{cookies := Cookies}) -> {Value, _} = maps:get(~"__Host-zev_snippets", Cookies), <<"__Host-zev_snippets=", Value/binary>>.
password() -> ~"a.long.password.for.test".
registration(Csrf, Password) -> uri_string:compose_query([
    {~"csrf", Csrf}, {~"email", ~"alice@example.test"},
    {~"password", Password}, {~"password_confirmation", Password}]).
message(Body) -> {match, [Message]} = re:run(Body, ~S"<p>([^<]*)</p>", [{capture, [1], binary}]), Message.
secure(Response) ->
    Headers = maps:get(headers, Response),
    ?assertEqual(~"no-store", maps:get(~"cache-control", Headers)),
    Expected = case maps:get(status, Response) of 303 -> ~"no-referrer"; _ -> ~"same-origin" end,
    ?assertEqual(Expected, maps:get(~"referrer-policy", Headers)).
assert_redirect(Response, Location) ->
    ?assertEqual(303, maps:get(status, Response)),
    ?assertEqual(Location, maps:get(~"location", maps:get(headers, Response))), secure(Response).

with_snippets(Fun) ->
    Directory = filename:join("/tmp", "zev-account-snippets-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Directory),
    Modules = [zev_account_fixture_accounts_page, zev_account_fixture_login_page, zev_account_fixture_config],
    try
        compile_snippet(Directory, "supabase_accounts_page.txt", zev_account_fixture_accounts_page),
        compile_snippet(Directory, "supabase_login.txt", zev_account_fixture_login_page),
        Config = ~"-module(zev_account_fixture_config). -export([provider_auth/0]). provider_auth() -> zev_supabase_accounts_snippets_tests:provider_auth().",
        compile_source(Directory, zev_account_fixture_config, Config),
        Templates = maps:from_list([{Name, bbmustache:parse_binary(snippet(File))} || {Name, File} <-
            [{~"account", "supabase_account_template.txt"}, {~"login", "supabase_login_template.txt"}]]),
        Fun(#{engine => mustache, engines => #{mustache => {zev_mustache, #{templates => Templates}}}, layout => false})
    after
        [begin code:purge(Module), code:delete(Module) end || Module <- Modules],
        erase(snippet_provider_auth), file:del_dir_r(Directory)
    end.
compile_snippet(Directory, File, Module) ->
    Source = binary:replace(snippet(File), ~"tasknotes", ~"zev_account_fixture", [global]),
    compile_source(Directory, Module, Source).
compile_source(Directory, Module, Source) ->
    Path = filename:join(Directory, atom_to_list(Module) ++ ".erl"),
    ok = file:write_file(Path, Source),
    {ok, Module, Binary, []} = compile:file(Path, [binary, return_errors, return_warnings]),
    {module, Module} = code:load_binary(Module, Path, Binary).
snippet(File) ->
    Root = filename:absname(filename:join(filename:dirname(?FILE), "../../..")),
    {ok, Source} = file:read_file(filename:join([Root, "docs/site/priv/docs/snippets", File])), Source.
