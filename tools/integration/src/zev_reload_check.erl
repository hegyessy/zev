%% Real CLI reloads, with explicit ownership of every shell and browser process.
-module(zev_reload_check).
-export([check/1, check/3]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    check(Root, Work, zev_tool_guide:fixture(Root, Work, "Reload Test"))
end).

check(Root, Work, Env) ->
    Browsers = string:trim(proplists:get_value("ZEV_TEST_BROWSERS", Env, os:getenv("ZEV_TEST_BROWSERS", ""))),
    %% A journey ends in polling mode, so every engine needs its own app.
    case string:split(Browsers, ",", all) of
        [_] -> ok;
        _ -> error({reload_browser_requires_one_engine, Browsers})
    end,
    BrowserCheck = Browsers =/= "",
    run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", "reload_example"], Work, Env),
    App = filename:join(Work, "reload_example"),
    case BrowserCheck of false -> ok; true -> ok = browser_routes(App) end,
    Port = zev_tool_http:free_port(), Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    Client = zev_tool_http:open(zev_reload_check),
    Server = start(App, filename:join(App, "src"), Env, Port, []),
    try
        serving(Server, Client, Base, "/", <<"Welcome to reload_example">>),
        zev_tool_process:output(Server, <<"Ze'ev dev: watching">>, 40000),
        contains(get(Client, Base, "/"), <<"/_zev/dev/">>), booted(Server),
        Finish = fun(Current) -> smoke(Current, App, Env, Port, Client, Base) end,
        case BrowserCheck of
            false -> Finish(Server);
            true -> browser(Root, Server, App, Env, Port, Client, Base, Finish)
        end
    after zev_tool_process:stop(Server), zev_tool_http:close(Client) end.

browser_routes(App) ->
    Source = filename:join(App, "src/reload_example.erl"),
    ok = zev_tool_files:replace(Source, <<"views =>">>,
        "middleware => [fun(Ctx, Next) -> zev_http:header(<<\"content-security-policy\">>, "
        "<<\"default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'\">>, "
        "Next(Ctx)) end], views =>"),
    zev_tool_files:replace(Source, <<"routes() ->\n    [">>,
        "routes() ->\n    [\n        {post, <<\"/\">>, fun(_) -> zev_http:html(422, "
        "<<\"<!doctype html><html><body><h1>Post validation</h1></body></html>\">>) end},").

browser(Root, Server, App, Env, Port, Client, Base, Finish) ->
    Control = filename:join(App, ".browser-restart"),
    BrowserEnv = [{"ZEV_TEST_APP", App}, {"ZEV_TEST_BASE", Base}, {"ZEV_BROWSER_RESTART", Control} | Env],
    Process = zev_tool_browser:start(Root, "browser_reload_test.ts", ["-A"], Root, BrowserEnv),
    Context = #{app => App, env => Env, port => Port, client => Client, base => Base,
        control => Control, deadline => erlang:monotonic_time(millisecond) + 240000, finish => Finish},
    try browser_loop(Process, Server, Context)
    after zev_tool_process:stop(Process) end.

browser_loop(Process, Server, #{app := App, env := Env, port := Port, client := Client,
        base := Base, control := Control, deadline := Deadline, finish := Finish} = Context) ->
    case zev_tool_process:snapshot(Process) of
        #{status := 0, output := Output} -> ct:pal("~ts", [Output]), Finish(Server);
        #{status := running} ->
            case erlang:monotonic_time(millisecond) < Deadline of
                false -> error({browser_timeout, zev_tool_process:snapshot(Server), zev_tool_process:snapshot(Process)});
                true -> ok
            end,
            case file:read_file(Control) of
                {ok, <<"runtime">>} ->
                    zev_tool_process:quit(Server),
                    Restart = start(App, App, Env, Port, []),
                    try
                        booted(Restart), until(Restart, fun(_) -> byte_size(get(Client, Base, "/")) > 0 end),
                        ok = file:delete(Control),
                        browser_loop(Process, Restart, Context)
                    after zev_tool_process:stop(Restart) end;
                {ok, <<"polling">>} ->
                    Expression = io_lib:format("zev_dev:stop(reload_example), "
                        "zev_dev:start(reload_example, ~tp, #{reload_transport => polling}).~n", [App]),
                    ok = zev_tool_process:send(Server, iolist_to_binary(Expression)), ok = file:delete(Control),
                    browser_loop(Process, Server, Context);
                {error, enoent} -> timer:sleep(50),
                    browser_loop(Process, Server, Context);
                Other -> error({invalid_browser_restart, Other})
            end;
        State -> error({browser_failed, zev_tool_process:snapshot(Server), State})
    end.

smoke(Server, App, Env, Port, Client, Base) ->
    Template = filename:join(App, "priv/views/home.mustache"), OriginalTemplate = zev_tool_files:read(Template),
    ok = zev_tool_files:write(Template, [OriginalTemplate, "<p>template-one</p>"]),
    serving(Server, Client, Base, "/", <<"template-one">>),
    Css = filename:join(App, "priv/static/site.css"),
    ok = zev_tool_files:write(Css, [zev_tool_files:read(Css), "\n/* css-reloaded */\n"]),
    serving(Server, Client, Base, "/static/site.css", <<"css-reloaded">>),
    Added = filename:join(App, "priv/static/added.txt"), ok = zev_tool_files:write(Added, <<"new asset">>),
    until(Server, fun(_) -> get(Client, Base, "/static/added.txt") =:= <<"new asset">> end),
    Offset1 = offset(Server), ok = file:delete(Added),
    until(Server, fun(State) -> log_has(State, <<"resources refreshed">>, Offset1) andalso
        missing(Client, Base, "/static/added.txt") end),
    Page = filename:join(App, "src/reload_example_home_page.erl"), OriginalPage = zev_tool_files:read(Page),
    contains(OriginalPage, <<"Welcome to reload_example">>),
    ok = zev_tool_files:write(Page, title(OriginalPage, <<"Code reloaded">>)),
    serving(Server, Client, Base, "/", <<"Code reloaded">>),
    Offset2 = offset(Server), ok = zev_tool_files:write(Page, <<"this is not valid Erlang.\n">>),
    log(Server, <<"compilation failed">>, Offset2), contains(get(Client, Base, "/"), <<"Code reloaded">>),
    Offset3 = offset(Server), ok = zev_tool_files:write(Template, [OriginalTemplate, "<p>template-two</p>"]),
    log(Server, <<"compilation failed">>, Offset3),
    contains(get(Client, Base, "/"), <<"Code reloaded">>), absent(get(Client, Base, "/"), <<"template-two">>),
    ok = zev_tool_files:write(Page, title(OriginalPage, <<"Recovered build">>)),
    until(Server, fun(_) -> Html = get(Client, Base, "/"),
        has(Html, <<"Recovered build">>) andalso has(Html, <<"template-two">>) end),
    run([filename:join(App, "bin/zev"), "g", "page", "about"], App, Env),
    serving(Server, Client, Base, "/about", <<"<h1>about</h1>">>),
    Header = filename:join(App, "include/title.hrl"),
    ok = zev_tool_files:write(Header, <<"-define(TITLE, <<\"Header one\">>).\n">>),
    WithHeader = binary:replace(OriginalPage, <<"-behaviour(zev_page).">>,
        <<"-behaviour(zev_page).\n-include(\"title.hrl\").">>),
    ok = zev_tool_files:write(Page, binary:replace(WithHeader, <<"<<\"Welcome to reload_example\">>">>, <<"?TITLE">>, [global])),
    serving(Server, Client, Base, "/", <<"Header one">>),
    ok = zev_tool_files:write(Header, <<"-define(TITLE, <<\"Header two\">>).\n">>),
    serving(Server, Client, Base, "/", <<"Header two">>),
    Offset4 = offset(Server), Routes = filename:join(App, "src/reload_example.erl"),
    Lines = binary:split(zev_tool_files:read(Routes), <<"\n">>, [global]),
    ok = zev_tool_files:write(Routes, lists:join(<<"\n">>, [Line || Line <- Lines,
        not has(Line, <<"zev_view:page(reload_example_about_page)">>)])),
    ok = file:delete(filename:join(App, "src/reload_example_about_page.erl")),
    until(Server, fun(State) -> log_has(State, <<"reloaded.">>, Offset4) andalso missing(Client, Base, "/about") end),
    Offset5 = offset(Server), ok = zev_tool_files:write(Template, <<"{{> missing_partial}}">>),
    log(Server, <<"resource refresh failed">>, Offset5), contains(get(Client, Base, "/"), <<"template-two">>),
    ok = zev_tool_files:write(Template, [OriginalTemplate, "<p>startup-recovered</p>"]),
    serving(Server, Client, Base, "/", <<"startup-recovered">>),
    Config = filename:join(App, "rebar.config"), OriginalConfig = zev_tool_files:read(Config),
    Offset6 = offset(Server), ok = zev_tool_files:write(Config, [OriginalConfig, "\n% changed build settings\n"]),
    log(Server, <<"restart the server to apply">>, Offset6),
    ok = zev_tool_files:write(Page, title(OriginalPage, <<"Should wait">>)), timer:sleep(1500),
    absent(get(Client, Base, "/"), <<"Should wait">>), ok = zev_tool_files:write(Config, OriginalConfig),
    serving(Server, Client, Base, "/", <<"Should wait">>),
    ok = zev_tool_process:send(Server, <<"zev_dev:stop(reload_example).\n">>),
    until(Server, fun(_) -> Html = get(Client, Base, "/"), has(Html, <<"Should wait">>) andalso
        not has(Html, <<"/_zev/dev/">>) end),
    zev_tool_process:quit(Server),
    without_browser(App, Env, Port, Client, Base, Template, OriginalTemplate),
    without_reload(App, Env, Port, Client, Base, Template, OriginalTemplate),
    ct:pal("Reload smoke passed: CLI/subdirectory/path spaces, templates, CSS, asset addition/removal, "
        "Erlang code/headers/module removal, compile-failure isolation, generated routes, startup recovery, "
        "build-setting guard, watcher-stop cleanup and both opt-out modes.").

without_browser(App, Env, Port, Client, Base, Template, Original) ->
    Server = start(App, App, Env, Port, ["--no-browser-reload"]),
    try
        serving(Server, Client, Base, "/", <<"Should wait">>), booted(Server),
        zev_tool_process:output(Server, <<"Ze'ev dev: watching">>, 40000), absent(get(Client, Base, "/"), <<"/_zev/dev/">>),
        ok = zev_tool_files:write(Template, [Original, "<p>watch-without-browser</p>"]),
        serving(Server, Client, Base, "/", <<"watch-without-browser">>), zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server) end.
without_reload(App, Env, Port, Client, Base, Template, Original) ->
    Server = start(App, App, Env, Port, ["--no-reload"]),
    try
        serving(Server, Client, Base, "/", <<"Should wait">>), booted(Server),
        ok = zev_tool_files:write(Template, [Original, "<p>must-not-reload</p>"]), timer:sleep(1500),
        Html = get(Client, Base, "/"), contains(Html, <<"Should wait">>),
        absent(Html, <<"must-not-reload">>), absent(Html, <<"/_zev/dev/">>),
        #{output := Output} = zev_tool_process:snapshot(Server), absent(Output, <<"Ze'ev dev: watching">>),
        zev_tool_process:quit(Server)
    after zev_tool_process:stop(Server) end.

start(App, Cwd, Env, Port, Flags) -> zev_tool_process:start(
    [filename:join(App, "bin/zev"), "server", "--port", integer_to_list(Port) | Flags], #{cwd => Cwd, env => Env, pty => true}).
booted(Server) -> zev_tool_process:output(Server, <<"Ze'ev app reload_example started\\.">>, 40000).
serving(Server, Client, Base, Path, Text) -> until(Server, fun(_) -> has(get(Client, Base, Path), Text) end).
until(Server, Predicate) -> zev_tool_process:until(Server, Predicate, 40000).
get(Client, Base, Path) -> zev_tool_http:get(Client, Base ++ Path).
missing(Client, Base, Path) -> case zev_tool_http:request(Client, get, {Base ++ Path, []}, []) of
    {ok, {{_, 404, _}, _, _}} -> true; _ -> false end.
offset(Server) -> #{output := Output} = zev_tool_process:snapshot(Server), byte_size(Output).
log(Server, Text, Offset) -> until(Server, fun(State) -> log_has(State, Text, Offset) end).
log_has(#{output := Output}, Text, Offset) -> has(binary:part(Output, Offset, byte_size(Output) - Offset), Text).
title(Source, New) -> binary:replace(Source, <<"Welcome to reload_example">>, New, [global]).
has(Bytes, Text) -> binary:match(Bytes, Text) =/= nomatch.
contains(Bytes, Text) -> true = has(Bytes, Text), ok.
absent(Bytes, Text) -> false = has(Bytes, Text), ok.
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
