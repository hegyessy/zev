%% Private filesystem controls: never part of the guide app or its HTTP routes.
-module(live_driver).
-export([start/1]).
start(Path) -> spawn(fun() -> loop(Path) end).
loop(Path) ->
    case file:read_file(Path) of
        {ok, Bytes} ->
            ok = file:delete(Path),
            #{~"id" := Id, ~"op" := Op} = json:decode(Bytes),
            Result = command(Op),
            Reply = json:encode(#{id => Id, result => Result}),
            ok = file:write_file(Path ++ ".reply.tmp", Reply),
            ok = file:rename(Path ++ ".reply.tmp", Path ++ ".reply");
        {error, enoent} -> ok
    end,
    receive stop -> ok after 50 -> loop(Path) end.
command(~"reset") -> live_members_store:reset(), true;
command(~"revoke-alice") -> live_members_store:revoke(~"alice"), true;
command(~"crash") ->
    #{subscribers := Pids} = live_members_store:stats(),
    [exit(Pid, kill) || Pid <- Pids], true;
command(~"stats") ->
    Stats = live_members_store:stats(),
    Stats#{subscribers := length(maps:get(subscribers, Stats)), saved => live_members_store:read()}.
