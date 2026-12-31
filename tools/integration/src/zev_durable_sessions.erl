%% The guide runs in standalone consumers and separate, test-owned Erlang VMs.
-module(zev_durable_sessions).
-export([check/2]).

check(Root, Options) -> zev_tool_files:temporary(fun(Work) ->
    %% The local demo helper belongs to the OTP-only tooling project.
    true = code:add_patha(filename:join(Root, "tools/_build/default/lib/zev_tools/ebin")),
    Env = zev_tool_registry:fixture(Root, Work, maps:get(published, Options),
        zev_tool_git:environment("Durable Session Test")),
    App = filename:join(Work, "preferences"),
    ok = zev_durable_demo:prepare(Root, App, false),
    Config = filename:join(App, "rebar.config"),
    ok = zev_tool_files:write(Config, [zev_tool_files:read(Config), "\n", zev_tool_registry:entry(Root, Env)]),
    run(["rebar3", "compile"], App, Env),
    Packages = zev_tool_distribution:packages(),
    DemoPackages = lists:usort(lists:append([maps:get(Name, Packages) ||
        Name <- ["zev", "zev_csrf", "zev_session_mnesia", "zev_env"]])),
    DemoPackages = zev_durable_demo:packages(),
    Expected = lists:usort(["durable_preferences" | DemoPackages]),
    zev_tool_distribution:closure(App, Expected),
    {ok, Lock} = file:read_file(filename:join(App, "rebar.lock")),
    zev_tool_shell:run(["rebar3", "shell", "--config", "config/sys.config", "--apps", "zev_session_mnesia"],
        [<<"zev_session_mnesia">>], App, Env, "ok = zev_session_mnesia:install(#{table => preference_sessions})"),
    documented_shell(App, Env),
    run(zev_durable_demo:runtime(App, install, false), App, Env),
    [http_restart(App, Env, Mode) || Mode <- [shutdown, crash]],
    run(["erlc", "-o", Work, filename:join(Root, "scripts/fixtures/durable_session_lifecycle.erl")], Work, Env),
    [lifecycle(App, Work, Env, Mode) || Mode <- [shutdown, crash]],
    local_helper(Root, Work, Env),
    case maps:get(browsers, Options) of [] -> ok; Engines -> browsers(Root, App, Work, Env, Engines, Options) end,
    {ok, Lock} = file:read_file(filename:join(App, "rebar.lock")),
    zev_tool_distribution:closure(App, Expected),
    ct:pal("Durable session external-install and process-restart checks passed.")
end).

documented_shell(App, Env) ->
    Port = zev_tool_http:free_port(), Base = base("127.0.0.1", Port),
    Client = zev_tool_http:open(zev_durable_documented),
    Shell = zev_tool_process:start(["rebar3", "shell", "--config", "config/sys.config", "--apps", "durable_preferences"],
        #{cwd => App, env => [{"PORT", integer_to_list(Port)} | Env], pty => true}),
    try
        ready(Shell, Client, Base),
        zev_tool_process:output(Shell, ~B"durable_preferences is ready at http://127\.0\.0\.1:", 90000),
        zev_tool_process:quit(Shell)
    after zev_tool_process:stop(Shell), zev_tool_http:close(Client) end.

http_restart(App, Env, Mode) ->
    Port = zev_tool_http:free_port(),
    Clients = [{zev_tool_http:open(Profile), base(Host, Port)} || {Profile, Host} <-
        [{zev_durable_loopback, "127.0.0.1"}, {zev_durable_localhost, "localhost"}]],
    try
        Credentials = with_server(App, Env, Port, Mode, fun() ->
            [begin
                {ok, {{_, 200, _}, Headers, Body}} = get(Client, Base, []),
                "no-store" = proplists:get_value("cache-control", Headers),
                CookieHeader = list_to_binary(proplists:get_value("set-cookie", Headers)),
                contains(CookieHeader, <<"HttpOnly">>),
                [Cookie | _] = binary:split(CookieHeader, <<";">>, [global]),
                %% Save and Forget forms use the same session token.
                [Csrf] = lists:usort([Value || {<<"csrf">>, Value} <- zev_tool_html:fields(Body)]),
                true = byte_size(Csrf) > 0,
                post(Client, Base ++ "/", [{"csrf", Csrf}, {"name", "Ada"}], "http://hostile.invalid", [], 403),
                post(Client, Base ++ "/", [{"csrf", Csrf}, {"name", ""}], Base, [], 422),
                Saved = post(Client, Base ++ "/", [{"csrf", Csrf}, {"name", "Ada <script>"}], Base, [], 200),
                contains(Saved, <<"Ada &lt;script&gt;">>), nomatch = binary:match(Saved, <<"<script>">>),
                {Cookie, Csrf}
            end || {Client, Base} <- Clients]
        end),
        with_server(App, Env, Port, Mode, fun() ->
            [begin
                {ok, {{_, 200, _}, _, Body}} = get(Client, Base, []), contains(Body, <<"Ada &lt;script&gt;">>),
                %% The pre-restart form retains its original CSRF token.
                post(Client, Base ++ "/", [{"csrf", Csrf}, {"name", "Grace"}], Base, [], 200),
                Forgotten = forget(Client, Base, Csrf),
                contains(Forgotten, <<"Nothing remembered yet.">>)
            end || {{Client, Base}, {_, Csrf}} <- lists:zip(Clients, Credentials)]
        end),
        with_server(App, Env, Port, Mode, fun() ->
            [begin
                {ok, {{_, 200, _}, _, Body}} = get(Client, Base, []), contains(Body, <<"Nothing remembered yet.">>),
                Replay = zev_tool_http:open(zev_durable_replay),
                try
                    %% Replay the old cookie without accepting replacement cookies.
                    ok = httpc:set_options([{cookies, disabled}], Replay),
                    {ok, [{cookies, disabled}]} = httpc:get_options([cookies], Replay),
                    Headers = [{"cookie", binary_to_list(Cookie)}],
                    {ok, {{_, 200, _}, _, Replayed}} = get(Replay, Base, Headers),
                    contains(Replayed, <<"Nothing remembered yet.">>),
                    post(Replay, Base ++ "/", [{"csrf", Csrf}, {"name", "Resurrected"}], Base, Headers, 403)
                after zev_tool_http:close(Replay) end
            end || {{Client, Base}, {Cookie, Csrf}} <- lists:zip(Clients, Credentials)]
        end),
        ct:pal("Passed: both origins, CSRF, validation, escaping, saved name and revocation after ~p.", [Mode])
    after [zev_tool_http:close(Client) || {Client, _} <- Clients] end.

lifecycle(App, Work, Env, Mode) ->
    Database = filename:join(Work, atom_to_list(Mode) ++ "-store"),
    Prefix = lists:flatten(io_lib:format("application:set_env(mnesia, dir, ~tp), "
        "{ok, _} = application:ensure_all_started(zev_session_mnesia), ", [Database])),
    Args = ["erl", "-noshell", "-pa", Work | zev_durable_demo:paths(App)] ++ ["-eval"],
    Writer = zev_tool_process:start(Args ++ [Prefix ++ "durable_session_lifecycle:seed()."], #{cwd => Work, env => Env}),
    try
        zev_tool_process:output(Writer, <<"[\r\n]DURABLE_ACK\r?\n">>, 30000),
        terminate(Writer, Mode)
    after zev_tool_process:stop(Writer) end,
    timer:sleep(1200), %% Expire short lifetimes while no Erlang VM is running.
    contains(run(Args ++ [Prefix ++ "durable_session_lifecycle:verify()."], Work, Env), <<"DURABLE_VERIFIED">>),
    ct:pal("Passed: create/save/touch/renew/revoke and offline idle/absolute expiry after ~p.", [Mode]).

local_helper(Root, Work, Env) ->
    %% Exercise the exact local walkthrough commands, including inherited stdin.
    Demo = filename:join(Work, "local demo"),
    Commands = zev_tool_files:read(filename:join(Root, "docs/site/priv/docs/snippets/durable_sessions_try.txt")),
    [Build, Prepare, Install, Serve] = [[case Token of
        "/tmp/zev-durable-preferences" -> Demo; _ -> Token end || Token <- string:lexemes(binary_to_list(Line), " ")] ||
        Line <- binary:split(Commands, <<"\n">>, [global, trim_all])],
    run(Build, Root, Env), run(Prepare, Root, Env),
    #{status := 1, output := Refusal} = zev_tool_process:capture(Prepare,
        #{cwd => Root, env => Env}, 180000), contains(Refusal, <<"refusing_to_overwrite">>),
    run(Install, Root, Env),
    Port = zev_tool_http:free_port(), Client = zev_tool_http:open(zev_durable_local_helper),
    Shell = zev_tool_process:start(Serve ++ ["--port", integer_to_list(Port)],
        #{cwd => Root, env => Env, pty => true}),
    try
        ready(Shell, Client, base("127.0.0.1", Port)),
        zev_tool_process:output(Shell, <<"Eshell">>, 90000),
        zev_tool_process:quit(Shell)
    after zev_tool_process:stop(Shell), zev_tool_http:close(Client) end.

browsers(Root, App, Work, Env, Engines, Options) ->
    Port = zev_tool_http:free_port(), Control = filename:join(Work, "restart"),
    Client = zev_tool_http:open(zev_durable_browser), Server = start(App, Env, Port),
    try
        ready(Server, Client, base("localhost", Port)),
        Browser = zev_tool_browser:start(Root, "durable_sessions_test.ts", ["-A"], App,
            [{"ZEV_TEST_BASE", base("localhost", Port)}, {"ZEV_BROWSER_RESTART", Control},
             {"ZEV_TEST_BROWSERS", lists:flatten(lists:join(",", Engines))} |
                screenshots_env(Options) ++ Env]),
        try browser_loop(Browser, Server, App, Env, Port, Client, Control,
            erlang:monotonic_time(millisecond) + 180000)
        after zev_tool_process:stop(Browser) end
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

screenshots_env(Options) ->
    case maps:get(screenshots, Options) of
        undefined -> [{"DURABLE_SCREENSHOTS", false}];
        Directory -> [{"DURABLE_SCREENSHOTS", Directory}]
    end.

browser_loop(Browser, Server, App, Env, Port, Client, Control, Deadline) ->
    case zev_tool_process:snapshot(Browser) of
        #{status := 0, output := Output} -> ct:pal("~ts", [Output]);
        #{status := running} ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> ok;
                false -> error({browser_timeout, zev_tool_process:snapshot(Server), zev_tool_process:snapshot(Browser)})
            end,
            case file:read_file(Control) of
                {ok, <<"SIGKILL">>} ->
                    terminate(Server, crash),
                    Restart = start(App, Env, Port),
                    try
                        ready(Restart, Client, base("localhost", Port)),
                        ok = file:delete(Control),
                        browser_loop(Browser, Restart, App, Env, Port, Client, Control, Deadline)
                    after zev_tool_process:stop(Restart) end;
                {error, enoent} -> timer:sleep(50),
                    browser_loop(Browser, Server, App, Env, Port, Client, Control, Deadline);
                Other -> error({invalid_browser_restart, Other})
            end;
        State -> error({browser_failed, zev_tool_process:snapshot(Server), State})
    end.

with_server(App, Env, Port, Mode, Fun) ->
    Server = start(App, Env, Port), Probe = zev_tool_http:open(zev_durable_probe),
    try
        ready(Server, Probe, base("127.0.0.1", Port)),
        Result = Fun(), terminate(Server, Mode), Result
    after zev_tool_process:stop(Server), zev_tool_http:close(Probe) end.
start(App, Env, Port) -> zev_tool_process:start(zev_durable_demo:runtime(App, serve, false),
    #{cwd => App, env => [{"PORT", integer_to_list(Port)} | Env]}).
terminate(Server, Mode) ->
    Signal = case Mode of shutdown -> 15; crash -> 9 end,
    ok = zev_tool_process:signal(Server, Signal),
    #{status := Status} = zev_tool_process:until(Server, fun(#{status := S}) -> S =/= running end, 10000),
    case Mode of shutdown -> 0 = Status; crash -> {signal, sigkill, _} = Status end.
ready(Server, Client, Base) -> zev_tool_process:until(Server,
    fun(_) -> byte_size(zev_tool_http:get(Client, Base ++ "/")) > 0 end, 90000).
base(Host, Port) -> "http://" ++ Host ++ ":" ++ integer_to_list(Port).
get(Client, Base, Headers) -> zev_tool_http:request(Client, get, {Base ++ "/", Headers}, [{timeout, 5000}]).
forget(Client, Base, Csrf) ->
    {ok, {{_, 303, _}, Headers, _}} = zev_tool_http:post_form(Client, Base ++ "/forget",
        [{"csrf", Csrf}], [{"origin", Base}], [{timeout, 5000}]),
    "/" = proplists:get_value("location", Headers),
    Cookie = proplists:get_value("set-cookie", Headers),
    {match, _} = re:run(Cookie, "^[^=]+=;"),
    {match, _} = re:run(Cookie, "max-age=0", [caseless]),
    %% httpc's memory jar retains Max-Age=0 as an empty session cookie.
    %% Check the expiry on the wire, then apply it to this single-cookie jar.
    ok = httpc:reset_cookies(Client),
    {ok, {{_, 200, _}, _, Body}} = get(Client, Base, []), Body.
post(Client, Url, Fields, Origin, Headers, Expected) ->
    case zev_tool_http:post_form(Client, Url, Fields, [{"origin", Origin} | Headers], [{timeout, 5000}]) of
        {ok, {{_, 303, _}, ResponseHeaders, _}} ->
            {ok, {{_, Expected, _}, _, Body}} = zev_tool_http:request(Client, get,
                {uri_string:resolve(proplists:get_value("location", ResponseHeaders), Url), Headers}, []), Body;
        {ok, {{_, Expected, _}, _, Body}} -> Body;
        Other -> error({unexpected_form_response, Expected, Other})
    end.
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
contains(Bytes, Text) -> true = binary:match(Bytes, Text) =/= nomatch, ok.
