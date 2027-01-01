-module(zev_tailwind_tests).
-include_lib("eunit/include/eunit.hrl").

binary_version_test() -> with_compiler(fun(Root, _) ->
    Config = zev_tailwind:config(Root),
    write_config(Root, Config#{version => ~"4.3.3"}),
    ok = file:write_file(filename:join(Root, "assets/tailwind.css"), ~"compiled"),
    ?assertEqual(ok, zev_tailwind:build(Root))
end).

build_publication_and_errors_test() -> with_compiler(fun(Root, Exe) ->
    Input = filename:join(Root, "assets/tailwind.css"),
    Output = filename:join(Root, "priv/static/built/tailwind.css"),
    ok = file:write_file(Input, <<"before">>),
    ok = zev_tailwind:build(Root),
    ?assertEqual({ok, <<"before">>}, file:read_file(Output)),
    ok = file:write_file(Input, <<"after">>),
    #{port := Port} = Build = zev_tailwind:start(Root),
    wait(Port),
    %% A successful build still cannot change public CSS until publication.
    ?assertEqual({ok, <<"before">>}, file:read_file(Output)),
    ok = zev_tailwind:publish(Build),
    ?assertEqual({ok, <<"after">>}, file:read_file(Output)),
    ok = file:write_file(Input, <<"fail">>),
    ?assertThrow({tailwind_error, _}, zev_tailwind:build(Root)),
    ?assertEqual({ok, <<"after">>}, file:read_file(Output)),
    ?assertEqual([], filelib:wildcard(filename:join(Root, "_build/tailwind/css-*.css"))),
    %% No execution of a modified cache entry, even when it is executable.
    ok = file:write_file(Exe, <<"#!/bin/sh\nexit 0\n">>),
    ?assertThrow({tailwind_error, _}, zev_tailwind:start(Root))
end).

cancel_compiler_test() -> with_compiler(fun(Root, _) ->
    ok = file:write_file(filename:join(Root, "assets/tailwind.css"), <<"wait">>),
    #{port := Port, stage := Stage} = Build = zev_tailwind:start(Root),
    ?assertMatch({os_pid, _}, erlang:port_info(Port, os_pid)),
    await_started(filename:join(Root, "started"), 100),
    ok = zev_tailwind:cancel(Build),
    timer:sleep(1100),
    ?assertNot(filelib:is_file(filename:join(Root, "orphan"))),
    ?assertEqual(undefined, erlang:port_info(Port)),
    ?assertNot(filelib:is_file(Stage))
end).

await_started(_, 0) -> error(no_compiler);
await_started(Path, Left) ->
    case filelib:is_regular(Path) of
        true -> ok;
        false -> timer:sleep(20), await_started(Path, Left - 1)
    end.

bounded_download_test() -> with_compiler(fun(_, Exe) ->
    {ok, Previous} = file:read_file(Exe),
    SHA = binary:encode_hex(crypto:hash(sha256, ~"good"), lowercase),
    Forbid = fun(Response, Limit, Expected) ->
        try install(Response, Exe, SHA, Limit) of
            _ -> error(accepted)
        catch throw:{tailwind_error, Message} ->
            ?assertEqual(Message, lists:flatten(Message)),
            Text = Message,
            ?assert(length(Text) < 150),
            ?assert(string:find(Text, Expected) =/= nomatch),
            ?assertEqual(nomatch, string:find(Text, "PRIVATE"))
        end,
        ?assertEqual({ok, Previous}, file:read_file(Exe)),
        ?assertEqual([], filelib:wildcard(Exe ++ ".download-*"))
    end,
    Forbid("200 OK\r\nContent-Length: 5\r\n\r\nextra", 4, "too large"),
    Forbid("200 OK\r\nConnection: close\r\n\r\nextra", 4, "too large"),
    Forbid("200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\ngoo\r\n2\r\nd!\r\n0\r\n\r\n", 4, "Cannot download"),
    Forbid({headers_only, "503 PRIVATE\r\nContent-Length: 999999999\r\n\r\n"}, 4, "HTTP 503"),
    Forbid("302 Redirect\r\nLocation: http://127.0.0.1/\r\n\r\n", 4, "Cannot download"),
    Forbid(["502 PRIVATE\r\nContent-Length: 7000\r\n\r\n", binary:copy(~"PRIVATE", 1000)], 8000, "HTTP 502"),
    Forbid("200 OK\r\nContent-Length: 4\r\n\r\noops", 4, "checksum"),
    ok = install("200 OK\r\nContent-Length: 4\r\n\r\ngood", Exe, SHA, 4),
    ?assertEqual({ok, ~"good"}, file:read_file(Exe)),
    ?assertEqual([], filelib:wildcard(Exe ++ ".download-*"))
end).

install(Response, Exe, SHA, Limit) ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {ip, {127,0,0,1}}, {active, false}]),
    {ok, Port} = inet:port(Listen),
    Owner = self(),
    Server = spawn_link(fun() ->
        {ok, Client} = gen_tcp:accept(Listen, 3000),
        {ok, _} = gen_tcp:recv(Client, 0, 3000),
        case Response of
            {headers_only, Headers} ->
                ok = gen_tcp:send(Client, ["HTTP/1.1 ", Headers]),
                {error, closed} = gen_tcp:recv(Client, 0, 2000),
                Owner ! {closed, self()};
            _ -> gen_tcp:send(Client, ["HTTP/1.1 ", Response])
        end,
        gen_tcp:close(Client)
    end),
    try zev_tailwind:install_url("https://127.0.0.1:" ++ integer_to_list(Port) ++ "/", {gen_tcp, []}, Exe, SHA, Limit)
    after
        try
            case Response of
                {headers_only, _} -> receive {closed, Server} -> ok after 2500 -> error(not_closed) end;
                _ -> ok
            end
        after unlink(Server), exit(Server, kill), gen_tcp:close(Listen) end
    end.

config_boundaries_test() -> with_compiler(fun(Root, _) ->
    #{input := _, output := _} = Config = zev_tailwind:config(Root),
    ok = file:write_file(filename:join(Root, "assets/tailwind.css"), ~"body{}"),
    ?assertEqual(ok, zev_tailwind:build(unicode:characters_to_binary(Root))),
    [begin
        write_config(Root, Config#{Key => Value}),
        ?assertThrow({tailwind_error, _}, zev_tailwind:config(Root))
    end || {Key, Value} <- [{input, "assets/../priv/secret.css"},
        {input, "/tmp/input.css"}, {output, "priv/static/site.css"},
        {output, "priv/static/built/../../escape.css"}, {version, "latest"},
        {unknown, true}, {input, [invalid]}, {version, 4}, {version, "4.3.3\n"}, {version, [invalid]}]],
    ok = file:delete(filename:join(Root, "tailwind.config")),
    ?assertEqual(none, zev_tailwind:start(Root))
end).

with_compiler(Fun) ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev tailwind " ++ integer_to_list(erlang:unique_integer([positive]))),
    Exe = filename:join([Root, "_build", "tailwind", "4.3.3", zev_tailwind:platform()]),
    Script = <<"#!/bin/sh\ncase $(cat \"$2\") in fail) exit 7;; noisy) printf '\\377';; wait) trap '' TERM; touch started; sleep 1; touch orphan;; esac\ncat \"$2\" > \"$4\"\n">>,
    ok = filelib:ensure_dir(Exe),
    ok = filelib:ensure_dir(filename:join(Root, "assets/tailwind.css")),
    ok = file:write_file(Exe, Script), ok = file:change_mode(Exe, 8#755),
    write_config(Root, #{version => "4.3.3", input => "assets/tailwind.css",
        output => "priv/static/built/tailwind.css", checksums =>
            #{zev_tailwind:platform() => binary:encode_hex(crypto:hash(sha256, Script), lowercase)}}),
    try Fun(Root, Exe) after file:del_dir_r(Root) end.
write_config(Root, Config) ->
    file:write_file(filename:join(Root, "tailwind.config"), io_lib:format("~tp.~n", [Config])).
wait(Port) -> receive
    {Port, {data, _}} -> wait(Port);
    {Port, {exit_status, 0}} -> ok
    after 2000 -> error(compiler_timeout)
end.

invalid_output_test() -> with_compiler(fun(Root, _) ->
    ok = file:write_file(filename:join(Root, "assets/tailwind.css"), ~"noisy"),
    ?assertEqual(ok, zev_tailwind:build(Root)),
    ?assertEqual({ok, ~"noisy"}, file:read_file(filename:join(Root, "priv/static/built/tailwind.css")))
end).

download_tls_policy_test() ->
    Options = zev_tailwind:tls_options([~"test CA"]),
    ?assertEqual(verify_peer, proplists:get_value(verify, Options)),
    ?assertEqual([~"test CA"], proplists:get_value(cacerts, Options)),
    Check = proplists:get_value(customize_hostname_check, Options),
    ?assert(is_function(proplists:get_value(match_fun, Check), 2)).
