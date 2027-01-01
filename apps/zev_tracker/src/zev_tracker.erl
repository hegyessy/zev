-module(zev_tracker).
-moduledoc """
Track local connections and share their current state with other servers.

One Erlang process owns the tracker and its monitors. Keep the returned
state in that process and pass it each monitor message through `down/2`.
Two connections can have the same authenticated identity. Each has a
distinct key for the lifetime of its membership.

```erlang
Local = zev_tracker:new(7, 100),
{ok, Key, Joined} = zev_tracker:track(self(), editor, 0, Local),
{First, Stream} = zev_tracker:next(Joined, zev_tracker:stream()),
{ok, Key, Moved} = zev_tracker:track(self(), editor, 42, Joined),
{Change, _} = zev_tracker:next(Moved, Stream).
```

Send `First` and `Change` in order to a `zev_replica` per receiving peer.
Each outgoing stream belongs to one destination. Keep the stream across
reconnects. Call `resync/1` on reconnect, after an uncertain send or when
a receiver requests a new snapshot. Call `next/2` periodically even when
idle, well before the receiver's lease expires. Use the latest tracker
when the transport has credit. This coalesces intermediate changes.

This library starts no services. The application chooses the transport,
authenticates peers and local members, bounds metadata and supplies new
boot numbers. Neither packet delivery nor membership is durable.
""".
-compile(warn_missing_doc).
-export([new/2, track/4, find/2, untrack/2, down/2, pids/1, entries/1,
         stream/0, resync/1, next/2, changes/2]).
-export_type([tracker/0, stream/0, entries/0, packet/0, changes/0]).

-record(local, {epoch :: pos_integer(), limit :: pos_integer(), next = 1 :: pos_integer(),
    members = #{} :: #{pid() => {pos_integer(), reference()}}, entries = #{} :: entries()}).
-record(stream, {epoch = 0 :: non_neg_integer(), seq = 0 :: non_neg_integer(),
    sent = none :: none | entries()}).

-doc "Connections owned by one local process.".
-opaque tracker() :: #local{}.
-doc "The last send to a particular peer, including its sequence.".
-opaque stream() :: #stream{}.
-doc "Connection numbers mapped to {Identity, Metadata} within one incarnation.".
-type entries() :: #{pos_integer() => {term(), term()}}.
-doc "Added rows, removed keys and changed metadata.".
-type changes() :: {[{term(), term(), term()}], [term()], [{term(), term()}]}.
-doc """
A snapshot, a set of membership and metadata changes, or a lease renewal.
Every packet carries the origin boot number followed by the sequence.
Snapshots contain {Key, Identity, Metadata} rows. See `changes/2` for patches.
""".
-type packet() :: {snapshot, pos_integer(), pos_integer(), [{pos_integer(), term(), term()}]}
                | {delta, pos_integer(), pos_integer(), changes()}
                | {renew, pos_integer(), pos_integer()}.

-doc """
Begin an origin with at most Limit concurrent connections. Epoch must
strictly increase each time this origin loses its state. Allocate it
outside the owner so a restart cannot reuse an old incarnation.
""".
-spec new(pos_integer(), pos_integer()) -> tracker().
new(Epoch, Limit) when is_integer(Epoch), Epoch > 0, is_integer(Limit), Limit > 0 ->
    #local{epoch = Epoch, limit = Limit}.

-doc """
Monitor a local connection or replace its metadata. Reusing the same
PID with a different identity starts a new membership with a fresh key.
Call this only after checking the connection's permissions.
""".
-spec track(pid(), term(), term(), tracker()) ->
    {ok, pos_integer(), tracker()} | {error, full}.
track(Pid, Identity, Meta, #local{members = Members, entries = Rows,
                                  limit = Limit, next = Next} = S)
        when is_pid(Pid), node(Pid) =:= node() ->
    case Members of
        #{Pid := {Key, _}} ->
            case maps:get(Key, Rows) of
                {Identity, _} ->
                    {ok, Key, S#local{entries = Rows#{Key := {Identity, Meta}}}};
                _ -> track(Pid, Identity, Meta, untrack(Pid, S))
            end;
        _ when map_size(Members) >= Limit -> {error, full};
        _ ->
            Ref = monitor(process, Pid),
            {ok, Next, S#local{next = Next+1, members = Members#{Pid => {Next, Ref}},
                               entries = Rows#{Next => {Identity, Meta}}}}
    end.

-doc "Look up a connection by its local process.".
-spec find(pid(), tracker()) -> {ok, pos_integer(), term(), term()} | error.
find(Pid, #local{members = Members, entries = Rows}) ->
    case Members of
        #{Pid := {Key, _}} ->
            {Id, Meta} = maps:get(Key, Rows),
            {ok, Key, Id, Meta};
        _ -> error
    end.

-doc "Remove a local membership and flush its monitor. Unknown PIDs are harmless.".
-spec untrack(pid(), tracker()) -> tracker().
untrack(Pid, #local{members = Members} = S) ->
    case Members of
        #{Pid := {Key, Ref}} ->
            demonitor(Ref, [flush]),
            remove(Pid, Key, S);
        _ -> S
    end.

-doc "Remove the monitored connection on death. Ignore unrelated and stale messages.".
-spec down(term(), tracker()) -> {ok, pos_integer(), term(), term(), tracker()} | ignore.
down({'DOWN', Ref, process, Pid, _}, #local{members = Members, entries = Rows} = S) ->
    case Members of
        #{Pid := {Key, Ref}} ->
            {Id, Meta} = maps:get(Key, Rows),
            {ok, Key, Id, Meta, remove(Pid, Key, S)};
        _ -> ignore
    end;
down(_, _) -> ignore.

remove(Pid, Key, #local{members = Members, entries = Rows} = S) ->
    S#local{members = maps:remove(Pid, Members), entries = maps:remove(Key, Rows)}.

-doc "List local connection processes, for example to revoke a user's memberships.".
-spec pids(tracker()) -> [pid()].
pids(#local{members = Members}) -> maps:keys(Members).

-doc "Read the live local connection table without monitor references.".
-spec entries(tracker()) -> entries().
entries(#local{entries = Rows}) -> Rows.

-doc "Start sending to a new destination. The first packet is a snapshot.".
-spec stream() -> stream().
stream() -> #stream{}.

-doc "Force the next send to carry a snapshot, preserving the sequence.".
-spec resync(stream()) -> stream().
resync(Stream) -> Stream#stream{sent = none}.

-doc """
Produce one packet and the next stream state. Use one stream per peer.
If a stream is lost, rotate the origin epoch before sending again to any
receiver retaining the old sequence. A wholesale replacement can be
smaller as a snapshot, so the change count never exceeds the local limit.

A tracker whose epoch is below the stream's breaks the increasing-epoch
rule of `new/2` and raises `stale_epoch`. The error carries neither the
tracker nor the stream. Start the origin again with a higher epoch.
""".
-spec next(tracker(), stream()) -> {packet(), stream()}.
next(#local{epoch = E, entries = Rows, limit = Limit},
     #stream{epoch = Previous, seq = Seq, sent = Old}) when E >= Previous ->
    N = Seq+1,
    Packet = case {Previous, Old} of
        {E, Rows} -> {renew, E, N};
        {E, Map} when is_map(Map) ->
            {Added, Removed, Updated} = Delta = changes(Map, Rows),
            case length(Added)+length(Removed)+length(Updated) > Limit of
                true -> snapshot(E, N, Rows);
                false -> {delta, E, N, Delta}
            end;
        _ -> snapshot(E, N, Rows)
    end,
    {Packet, #stream{epoch = E, seq = N, sent = Rows}};
%% A missing clause would raise function_clause with the tracker, and so
%% every identity and metadata value, in the frame.
next(#local{}, #stream{}) -> error(stale_epoch).

snapshot(E, N, Rows) ->
    {snapshot, E, N, [{Key, Id, Meta} || Key := {Id, Meta} <- Rows]}.

-doc """
Compare two keyed views. Return added {Key, Identity, Metadata} rows,
removed keys and updated {Key, Metadata} pairs. Keys must retain the same
identity across both views. A replacement connection needs a fresh key.
""".
-spec changes(map(), map()) -> changes().
changes(Old, New) ->
    Added = [{K, Id, M} || K := {Id, M} <- New, not is_map_key(K, Old)],
    Removed = [K || K := _ <- Old, not is_map_key(K, New)],
    Updated = [begin {Id, _} = maps:get(K, Old), {K, M} end ||
        K := {Id, M} = Row <- New, is_map_key(K, Old), map_get(K, Old) =/= Row],
    {Added, Removed, Updated}.
