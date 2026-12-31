-module(zev_tailwind_tests).
-include_lib("eunit/include/eunit.hrl").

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
    ok = zev_tailwind:cancel(Build),
    ?assertEqual(undefined, erlang:port_info(Port)),
    ?assertNot(filelib:is_file(Stage))
end).

config_boundaries_test() -> with_compiler(fun(Root, _) ->
    #{input := _, output := _} = Config = zev_tailwind:config(Root),
    [begin
        write_config(Root, Config#{Key => Value}),
        ?assertThrow({tailwind_error, _}, zev_tailwind:config(Root))
    end || {Key, Value} <- [{input, "assets/../priv/secret.css"},
        {input, "/tmp/input.css"}, {output, "priv/static/site.css"},
        {output, "priv/static/built/../../escape.css"}, {version, "latest"}]],
    ok = file:delete(filename:join(Root, "tailwind.config")),
    ?assertEqual(none, zev_tailwind:start(Root))
end).

with_compiler(Fun) ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev tailwind " ++ integer_to_list(erlang:unique_integer([positive]))),
    Exe = filename:join([Root, "_build", "tailwind", "4.3.3", zev_tailwind:platform()]),
    Script = <<"#!/bin/sh\ncase $(cat \"$2\") in fail) exit 7;; wait) exec sleep 20;; esac\ncat \"$2\" > \"$4\"\n">>,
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
