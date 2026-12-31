#!/usr/bin/env escript
%% -*- erlang -*-
-mode(compile).

%% Installed at PREFIX/bin/zev beside PREFIX/src and PREFIX/priv.
main(Args) ->
    {ok, Cwd} = file:get_cwd(),
    case {Args, project(Cwd)} of
        {["new" | _], _} -> bundled(Args);
        %% Doctor must work even when the pinned CLI cannot bootstrap or compile.
        {["doctor" | _], _} ->
            os:putenv("ZEV_DOCTOR_GLOBAL_BUNDLE", bundle()),
            bundled(Args);
        %% An app on Git releases pins a CLI that cannot move it to packages.
        {["registry" | _], _} -> bundled(Args);
        {_, none} -> bundled(Args);
        {_, Root} -> local(Root, Args)
    end.

project(Dir) ->
    case file:read_file_info(filename:join(Dir, ".zev")) of
        {ok, _} -> Dir;
        {error, enoent} ->
            case filename:dirname(Dir) of
                Dir -> none;
                Parent -> project(Parent)
            end;
        {error, Reason} -> fail(io_lib:format("Cannot inspect ~s/.zev: ~p", [Dir, Reason]))
    end.

local(Root, Args) ->
    Launcher = filename:join(Root, "bin/zev"),
    case filelib:is_regular(Launcher) of
        false -> fail("This app is missing bin/zev. Restore its launcher before running project commands.");
        true ->
            %% Preserve arguments and the real terminal; no shell command is constructed.
            {ok, Bytes} = file:read_file(Launcher),
            Interpreter = case Bytes of
                <<"#!/bin/sh\n", _/binary>> -> "/bin/sh";
                _ -> filename:join([code:root_dir(), "bin", "escript"])
            end,
            Port = open_port({spawn_executable, Interpreter},
                [exit_status, nouse_stdio, {args, [Launcher | Args]}]),
            receive {Port, {exit_status, Status}} -> ok end,
            %% zev new always uses this installed CLI, so a project's version alone
            %% cannot tell whether a new option is available to it.
            case Args of
                ["--version"] ->
                    io:format(standard_error, "zev: Reported by this app's pinned CLI (~ts). "
                        "The installed CLI, used by zev new, is ~ts.~n", [Launcher, installed_version()]);
                _ -> ok
            end,
            halt(Status)
    end.

installed_version() ->
    {ok, [{application, zev_cli, Properties}]} =
        file:consult(filename:join([bundle(), "src", "zev_cli.app.src"])),
    proplists:get_value(vsn, Properties).

bundle() -> filename:dirname(filename:dirname(filename:absname(escript:script_name()))).

bundled(Args) ->
    Bundle = bundle(),
    %% Compile this small, independent CLI in memory, as the project launcher does.
    %% This also avoids tying the installed command to one Erlang compiler version.
    lists:foreach(fun(Module) ->
        Source = filename:join([Bundle, "src", atom_to_list(Module) ++ ".erl"]),
        case compile:file(Source, [binary, report_errors, report_warnings, warnings_as_errors]) of
            {ok, Module, Beam} -> {module, Module} = code:load_binary(Module, Source, Beam);
            _ -> halt(1)
        end
    end, [zev_cli_files, zev_cli_scaffold, zev_cli]),
    halt(zev_cli:run(Args, Bundle)).

fail(Message) -> io:format(standard_error, "zev: ~ts~n", [Message]), halt(1).
