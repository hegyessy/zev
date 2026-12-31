%% A test owns its OS process; losing the owner also stops the process group.
-module(zev_tool_process).
-behaviour(gen_server).
-export([start/2, run/3, capture/3, snapshot/1, send/2, signal/2, stop/1, until/3,
    output/3, quit/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

%% Options: cwd, pty, and env pairs that add to the inherited environment;
%% {Name, false} removes an inherited variable for this process only.
%% With a log device, stream both channels there and retain only a diagnostic tail.
start(Command, Options) ->
    ok = manager(),
    {ok, Pid} = gen_server:start(?MODULE, {self(), Command, Options}, []),
    Pid.

%% erlexec's port program refuses to start without SHELL, which noninteractive
%% environments may not export; supply a fallback to that program only.
manager() ->
    Shell = case os:getenv("SHELL") of Unset when Unset =:= false; Unset =:= "" -> "/bin/sh"; Set -> Set end,
    case exec:start([{env, [{"SHELL", Shell}]}]) of
        {ok, _} -> ok;
        {error, {already_started, _}} -> ok
    end.

run(Command, Options, Timeout) ->
    #{status := Status, output := Output} = capture(Command, Options, Timeout),
    {Status, Output}.

capture(Command, Options, Timeout) ->
    Pid = start(Command, Options),
    try
        until(Pid, fun(#{status := S}) -> S =/= running end, Timeout)
    after stop(Pid) end.

snapshot(Pid) -> gen_server:call(Pid, snapshot).
send(Pid, Bytes) -> gen_server:call(Pid, {send, Bytes}).
signal(Pid, Signal) -> gen_server:call(Pid, {signal, Signal}).
stop(Pid) -> gen_server:stop(Pid, normal, 10000).

output(Pid, Pattern, Timeout) ->
    until(Pid, fun(#{output := Output}) -> re:run(Output, Pattern) =/= nomatch end, Timeout).

%% Interactive Erlang shells must acknowledge q(). with a successful exit.
quit(Pid) ->
    ok = send(Pid, <<"q().\n">>),
    #{status := 0} = until(Pid, fun(#{status := S}) -> S =/= running end, 10000),
    ok.

until(Pid, Predicate, infinity) -> await(Pid, Predicate, infinity);
until(Pid, Predicate, Timeout) ->
    await(Pid, Predicate, erlang:monotonic_time(millisecond) + Timeout).

await(Pid, Predicate, Deadline) ->
    State = snapshot(Pid),
    case Predicate(State) of
        true -> State;
        false ->
            case {maps:get(status, State), Deadline =:= infinity orelse erlang:monotonic_time(millisecond) < Deadline} of
                {running, true} -> timer:sleep(50), await(Pid, Predicate, Deadline);
                {running, false} -> error({process_timeout, State});
                _ -> error({process_exited_before_ready, State})
            end
    end.

init({Owner, [Program | Args], Options}) ->
    Executable = case filename:pathtype(Program) of
        absolute -> Program;
        _ -> case filename:split(Program) of
            [_] -> case os:find_executable(Program) of false -> error({missing_executable, Program}); P -> P end;
            _ -> filename:absname(Program, maps:get(cwd, Options))
        end
    end,
    Pty = case maps:get(pty, Options, false) of true -> [pty]; false -> [] end,
    {ok, Process, OsPid} = exec:run([Executable | Args], [monitor, stdin, stdout,
        stderr, {group, 0}, kill_group, {kill_timeout, 1},
        {cd, maps:get(cwd, Options)}, {env, maps:get(env, Options, [])} | Pty]),
    {ok, #{owner => erlang:monitor(process, Owner), process => Process, os_pid => OsPid,
        output => [], stdout => [], stderr => [], status => running,
        log => maps:get(log, Options, undefined)}}.

handle_call(snapshot, _, State) ->
    Reply = maps:with([os_pid, status], State),
    Streams = maps:map(fun(_, Chunks) -> iolist_to_binary(lists:reverse(Chunks)) end,
        maps:with([output, stdout, stderr], State)),
    {reply, maps:merge(Reply, Streams), State};
handle_call({send, Bytes}, _, State) -> {reply, exec:send(maps:get(os_pid, State), Bytes), State};
handle_call({signal, Signal}, _, State) -> {reply, exec:kill(maps:get(os_pid, State), Signal), State}.
handle_cast(_, State) -> {noreply, State}.
handle_info({Stream, OsPid, Bytes}, #{os_pid := OsPid, log := Log, output := Output} = State)
        when Log =/= undefined, (Stream =:= stdout orelse Stream =:= stderr) ->
    ok = file:write(Log, Bytes),
    Combined = iolist_to_binary([Output, Bytes]),
    Size = min(12000, byte_size(Combined)),
    {noreply, State#{output => [binary:part(Combined, byte_size(Combined) - Size, Size)]}};
handle_info({Stream, OsPid, Bytes}, #{os_pid := OsPid, output := Output} = State)
        when Stream =:= stdout; Stream =:= stderr ->
    {noreply, State#{output => [Bytes | Output], Stream => [Bytes | maps:get(Stream, State)]}};
handle_info({'DOWN', OsPid, process, Process, Reason}, #{os_pid := OsPid, process := Process} = State) ->
    %% erlexec sends TERM to descendants at parent exit; some can ignore it.
    kill_group(OsPid),
    Status = case Reason of
        normal -> 0;
        {exit_status, Raw} -> case exec:status(Raw) of {status, Code} -> Code; Signal -> Signal end;
        _ -> Reason
    end,
    {noreply, State#{status => Status}};
handle_info({'DOWN', Ref, process, _, _}, #{owner := Ref} = State) -> {stop, normal, State};
handle_info(_, State) -> {noreply, State}.

terminate(_, #{status := running, process := Process, os_pid := OsPid}) ->
    %% kill_group also removes descendants when the parent exits.
    Result = exec:stop_and_wait(Process, 5000),
    kill_group(OsPid),
    case Result of
        {error, timeout} -> error(process_cleanup_timeout);
        _ -> ok
    end;
terminate(_, _) -> ok.

kill_group(OsPid) ->
    %% erlexec's public kill API accepts managed positive PIDs only.
    Port = open_port({spawn_executable, "/bin/kill"}, [binary, exit_status, stderr_to_stdout,
        {args, ["-KILL", "--", "-" ++ integer_to_list(OsPid)]}]),
    killed(Port).
killed(Port) ->
    receive
        {Port, {data, _}} -> killed(Port);
        {Port, {exit_status, _}} -> ok
    after 1000 -> port_close(Port), error(group_cleanup_timeout)
    end.
