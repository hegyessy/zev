-module(zev_presence).
-moduledoc """
Track connected processes and their latest data in one owner process.

Keep the returned map in your server's state. For example, when a cursor
moves, take the caller's PID from the `gen_server` request and store
`zev_presence:put(Pid, Cursor, Cursors)`. Two tabs can have separate cursors.
To display them, read `zev_presence:values(Cursors)`.

Each new PID gets one process monitor. When a connection exits, the owner
receives a `'DOWN'` message. Pass it to `down/2` and keep the updated map.
The owner decides whether to notify readers. No Zev services need to run.

Only the owner should update the map, always using the latest returned
value. Call `remove/2` when a process leaves early. The Erlang runtime
cleans up any remaining monitors when the owner exits.
""".
-compile(warn_missing_doc).
-export([new/0, put/3, find/2, values/1, remove/2, down/2]).
-export_type([presence/1]).

-doc """
A PID-keyed map. Use `is_map_key/2` for membership and `map_size/1` for the
count, including in guards. Use this module's functions to access entries.
""".
-type presence(Data) :: #{pid() => {reference(), Data}}.

-doc "Start with no connections.".
-spec new() -> presence(none()).
new() -> #{}.

-doc "Add a process or update its data, keeping its existing monitor.".
-spec put(pid(), Data, presence(Data)) -> presence(Data).
put(Pid, Data, Presence) when is_pid(Pid) ->
    Ref = case Presence of
        #{Pid := {Existing, _}} -> Existing;
        _ -> monitor(process, Pid)
    end,
    Presence#{Pid => {Ref, Data}}.

-doc "Return the latest data for this PID, or `error` if absent.".
-spec find(pid(), presence(Data)) -> {ok, Data} | error.
find(Pid, Presence) ->
    case Presence of
        #{Pid := {_, Data}} -> {ok, Data};
        _ -> error
    end.

-doc "List the latest data for each tracked process in unspecified order.".
-spec values(presence(Data)) -> [Data].
values(Presence) -> [Data || _ := {_, Data} <- Presence].

-doc "Stop tracking a PID and discard its pending monitor message, if any.".
-spec remove(pid(), presence(Data)) -> presence(Data).
remove(Pid, Presence) ->
    case maps:take(Pid, Presence) of
        {{Ref, _}, Next} ->
            demonitor(Ref, [flush]),
            Next;
        error -> Presence
    end.

-doc """
Handle a monitor message. Return the departing PID, its last data and the
remaining map. Return `ignore` for stale or unrelated messages so the owner
can try another handler.
""".
-spec down(term(), presence(Data)) -> {pid(), Data, presence(Data)} | ignore.
down({'DOWN', Ref, process, Pid, _}, Presence) ->
    case Presence of
        #{Pid := {Ref, Data}} -> {Pid, Data, maps:remove(Pid, Presence)};
        _ -> ignore
    end;
down(_, _) -> ignore.
