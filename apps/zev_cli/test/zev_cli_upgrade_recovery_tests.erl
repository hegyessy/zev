%% Real Git and rebar3 exercise the lockfile restoration contract: stale fetched
%% dependencies must actually return to their original behavior after failure.
-module(zev_cli_upgrade_recovery_tests).
-include_lib("eunit/include/eunit.hrl").

real_rebar_recovery_test_() -> {timeout, 120, fun recovery/0}.
recovery() ->
    Root = filename:join("/tmp", "zev-recovery-" ++ integer_to_list(erlang:system_time(microsecond))),
    Repo = filename:join(Root, "repository"), App = filename:join(Root, "app with spaces"),
    ok = filelib:ensure_dir(filename:join(Repo, "marker")),
    ok = file:make_dir(App),
    try
        ok = command(Repo, "git", ["init", "-q"]),
        release(Repo, "0.1.0", old), release(Repo, "0.2.0", new),
        Config = iolist_to_binary(["%% Keep this comment and the other dependency's tag.\n{deps,[",
            dep(zev, Repo, "v0.1.0"), ",", dep(other, Repo, "v0.1.0"), "]}.\n"]),
        Script = iolist_to_binary(["\"rebar.config.script\" = SCRIPT,\nTool = ", dep(zev_tailwind, Repo, "v0.1.0"),
            ",\n[{deps,proplists:get_value(deps,CONFIG)++[Tool]}|proplists:delete(deps,CONFIG)].\n"]),
        write(App, "rebar.config", Config), write(App, "rebar.config.script", Script),
        write(App, ".zev", ~"recovery_app\n"),
        write(App, "src/recovery_app.app.src", ~"{application,recovery_app,[{vsn,\"0.1.0\"},{description,\"recovery fixture\"},{applications,[kernel,stdlib,zev]}]}.\n"),
        write(App, "test/recovery_app_tests.erl", ~"-module(recovery_app_tests).\n-include_lib(\"eunit/include/eunit.hrl\").\nold_version_test()->?assertEqual(old,zev:value()).\n"),
        %% The printed recovery's last command uses the same eunit command as
        %% generated bin/zev. This tiny fixture needs no framework CLI dependency.
        write(App, "bin/zev", ~"#!/bin/sh\nexec rebar3 eunit\n"),
        ok = file:change_mode(filename:join(App,"bin/zev"), 8#755),
        ok = command(App, "rebar3", ["compile"]),
        ok = command(App, "rebar3", ["eunit"]),
        Lock = read(App, "rebar.lock"),
        Project = #{root => App, build_root => App},
        Rebar = fun(Cwd, Args, _) -> element(1, process(Cwd, "rebar3", Args)) end,
        %% Model a terminated updater after it has fetched the new revision and
        %% written a new lock. A plain eunit must refetch the restored lock's ref.
        Interrupted = fun(Cwd, ["upgrade" | _] = Args, Env) ->
            0 = Rebar(Cwd, Args, Env), 23;
            (Cwd, Args, Env) -> Rebar(Cwd, Args, Env)
        end,
        ?assertEqual(1, zev_cli_upgrade:run(Project, #{}, Interrupted)),
        assert_original(App, Config, Script, Lock),
        ok = command(App, "rebar3", ["eunit"]),
        %% A real failed test keeps the new pins. Follow exactly the commands
        %% printed by the updater, including its quoted backup paths.
        {1, Output} = output(fun() -> zev_cli_upgrade:run(Project, #{}, Rebar) end),
        ?assertNotEqual(Config, read(App,"rebar.config")),
        ?assertNotEqual(Script, read(App,"rebar.config.script")),
        ?assertNotEqual(Lock, read(App,"rebar.lock")),
        ?assertNotEqual(nomatch, binary:match(read(App,"rebar.config"), list_to_binary(dep(other,Repo,"v0.1.0")))) ,
        Lines = [Line || <<"  ",Line/binary>> <- binary:split(Output,~"\n",[global]),
            binary:match(Line, ~"cp '") =:= {0,4} orelse Line =:= ~"bin/zev test"],
        ?assertEqual(4,length(Lines)),
        [ok = command(App, "sh", ["-c",binary_to_list(Line)]) || Line <- Lines],
        assert_original(App, Config, Script, Lock),
        ok = command(App, "rebar3", ["eunit"])
    after file:del_dir_r(Root) end.

release(Repo, Version, Value) ->
    [begin
        Base = "apps/" ++ atom_to_list(Name),
        write(Repo, Base ++ "/rebar.config", ~"{minimum_otp_vsn,\"28\"}.\n"),
        write(Repo, Base ++ "/src/" ++ atom_to_list(Name) ++ ".app.src", io_lib:format(
            "{application,~p,[{vsn,~tp},{description,\"fixture\"},{applications,[kernel,stdlib]}]}.~n", [Name,Version])),
        write(Repo, Base ++ "/src/" ++ atom_to_list(Name) ++ ".erl", io_lib:format(
            "-module(~p).~n-export([value/0]).~nvalue()->~p.~n", [Name,Value]))
    end || Name <- [zev,zev_tailwind,other]],
    command(Repo,"git",["add","."]),
    command(Repo,"git",["-c","commit.gpgsign=false","-c","user.name=Recovery Test","-c","user.email=test@example.invalid","commit","-qm",Version]),
    command(Repo,"git",["-c","tag.gpgsign=false","tag","v"++Version]).
dep(Name, Repo, Tag) -> lists:flatten(io_lib:format("{~p,{git_subdir,~tp,{tag,~tp},~tp}}",
    [Name,"file://"++Repo,Tag,"apps/"++atom_to_list(Name)])).
assert_original(App, Config, Script, Lock) ->
    ?assertEqual(Config,read(App,"rebar.config")), ?assertEqual(Script,read(App,"rebar.config.script")),
    ?assertEqual(Lock,read(App,"rebar.lock")).
write(Root, Name, Data) -> Path=filename:join(Root,Name),ok=filelib:ensure_dir(Path),ok=file:write_file(Path,Data).
read(Root,Name) -> {ok,Data}=file:read_file(filename:join(Root,Name)),Data.
command(Root,Exe,Args) -> case process(Root,Exe,Args) of
    {0,_}->ok; Other->error({command_failed,Exe,Args,Other}) end.
process(Root,Exe,Args) ->
    Port=open_port({spawn_executable,os:find_executable(Exe)},[binary,exit_status,stderr_to_stdout,{args,Args},{cd,Root}]),
    collect(Port,[]).
collect(Port,Acc) -> receive
    {Port,{data,D}} -> collect(Port,[D|Acc]);
    {Port,{exit_status,S}} -> {S,iolist_to_binary(lists:reverse(Acc))}
end.
output(Fun) ->
    Original=group_leader(), Collector=spawn(fun()->io_loop([]) end),
    group_leader(Collector,self()),
    try
        Result=Fun(), Collector!{get,self()},
        receive {output,Data}->{Result,Data} end
    after group_leader(Original,self()),Collector!stop end.
io_loop(Acc) -> receive
    {io_request,From,Ref,Request} ->
        Data=case Request of
            {put_chars,_,M,F,A}->apply(M,F,A);
            {put_chars,_,Chars}->Chars;
            {put_chars,M,F,A}->apply(M,F,A);
            {put_chars,Chars}->Chars
        end,
        From!{io_reply,Ref,ok},io_loop([Data|Acc]);
    {get,From}->From!{output,unicode:characters_to_binary(lists:reverse(Acc))},io_loop(Acc);
    stop->ok
end.
