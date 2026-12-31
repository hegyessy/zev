%% Execute a displayed Erlang expression through a real interactive shell.
-module(zev_tool_shell).
-export([run/5]).

run(Command, Apps, Cwd, Env, Expression) ->
    Shell = zev_tool_process:start(Command, #{cwd => Cwd, env => Env, pty => true}),
    try
        output(Shell, <<"Eshell">>),
        %% rebar exposes its prompt before asynchronously booting --apps.
        [output(Shell, case lists:member("server", Command) of
            true -> <<"Ze'ev app ", App/binary, " started\\.">>;
            false -> <<"Booted ", App/binary, "\\b">>
        end) || App <- Apps],
        ok = zev_tool_process:send(Shell, iolist_to_binary([Expression,
            ", io:format(\"~nZEV_TOOL_SHELL_OK~n\").\n"])),
        %% Match an output line, rather than the echoed input expression.
        output(Shell, <<"[\r\n]ZEV_TOOL_SHELL_OK\r?\n">>),
        zev_tool_process:quit(Shell)
    after zev_tool_process:stop(Shell) end.

output(Shell, Pattern) -> zev_tool_process:output(Shell, Pattern, 90000).
