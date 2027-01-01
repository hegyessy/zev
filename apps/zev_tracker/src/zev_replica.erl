-module(zev_replica).
-moduledoc """
Read one authenticated origin's contribution to a presence list.

Keep one replica per known source. Select it by the authenticated
connection, never by a field in a packet. Use a local monotonic clock
in milliseconds for every call. No clocks are compared between servers.

```erlang
Validate = fun(Id, Pos) -> is_atom(Id) andalso is_integer(Pos) end,
Empty = zev_replica:new(100, 500, Validate),
Now = erlang:monotonic_time(millisecond),
{ok, Current} = zev_replica:accept(First, Now, Empty),
{7, Rows} = zev_replica:view(Now, Current).
```

Here `First` is the snapshot in the `zev_tracker` example. The application
schedules its own expiry checks. When a view changes, notify local readers.
On a gap ask the sender to call `zev_tracker:resync/1`. If a receiver restarts
without its sequence state, establish a fresh connection and require a
snapshot. Retire the old connection before accepting new frames.

Membership is temporary evidence of activity. Never use it to grant access.
""".
-compile(warn_missing_doc).
-export([new/3, accept/3, view/2, expire/2]).
-export_type([replica/0]).

-record(replica, {limit :: pos_integer(), ttl :: pos_integer(),
    check :: fun((term(), term()) -> boolean()),
    seen = {0,0} :: {non_neg_integer(), non_neg_integer()}, until = none :: none | integer(),
    rows = #{} :: zev_tracker:entries(), high = 0 :: non_neg_integer()}).

-doc "Receiver state for a single trusted origin, including its last accepted sequence.".
-opaque replica() :: #replica{}.

-doc """
Set a positive row and change limit, a lease in milliseconds and a
predicate for each new or updated row. Use the same limit at both ends.
Bound the encoded frame before decoding it. The predicate should check
the size, shape and allowed values of both identity and metadata.
""".
-spec new(pos_integer(), pos_integer(), fun((term(), term()) -> boolean())) -> replica().
new(Limit, TTL, Validate) when is_integer(Limit), Limit > 0, is_integer(TTL), TTL > 0,
                               is_function(Validate, 2) ->
    #replica{limit = Limit, ttl = TTL, check = Validate}.

-doc """
Apply a complete packet or none of it. Only `ok` extends the lease.
Keep the returned state for every result. `ignored` means an old or
repeated frame. `resync` requires a snapshot. `invalid` means a malformed
transition or failed validation. Reject invalid input at the transport.
""".
-spec accept(term(), integer(), replica()) -> {ok | ignored | resync | invalid, replica()}.
accept(Packet, Now, Replica) when is_integer(Now) ->
    R = expire(Now, Replica),
    case Packet of
        {Kind, E, N} when Kind =:= renew -> receive_packet({E,N}, renew, Now, R);
        {Kind, E, N, Data} when Kind =:= snapshot; Kind =:= delta ->
            receive_packet({E,N}, {Kind,Data}, Now, R);
        _ -> {invalid, R}
    end.

receive_packet({E,N}, _, _, R) when not is_integer(E); E < 1; not is_integer(N); N < 1 ->
    {invalid, R};
receive_packet(Key, _, _, #replica{seen = Seen} = R) when Key =< Seen -> {ignored, R};
receive_packet({E,N} = Key, Body, Now, #replica{seen = {Last,Seq}, until = Until, ttl = TTL} = R) ->
    case Body of
        {snapshot, Rows} -> install(Key, Rows, E =:= Last, Now, R);
        _ when Until =:= none; E =/= Last; N =/= Seq+1 -> {resync, R};
        renew -> {ok, R#replica{seen = Key, until = Now+TTL}};
        {delta, Changes} -> patch(Key, Changes, Now, R)
    end.

install(Key, Rows, Same, Now, #replica{limit = Limit, ttl = TTL, check = Check} = R)
        when length(Rows) =< Limit ->
    Old = case Same of true -> R#replica.rows; false -> #{} end,
    High = case Same of true -> R#replica.high; false -> 0 end,
    try
        {Next, Max} = lists:foldl(fun({K,Id,M}, {Acc,H}) ->
            true = is_integer(K) andalso K > 0 andalso not is_map_key(K, Acc),
            true = K > High orelse element(1, maps:get(K, Old)) =:= Id,
            true = Check(Id,M),
            {Acc#{K => {Id,M}}, max(K,H)}
        end, {#{},High}, Rows),
        {ok, R#replica{seen = Key, rows = Next, high = Max, until = Now+TTL}}
    catch _:_ -> {invalid, R} end;
install(_, _, _, _, R) -> {invalid, R}.

patch(Key, {Add, Del, Move}, Now, #replica{rows = Rows, high = High, ttl = TTL,
                                           check = Check, limit = Limit} = R)
        when length(Add)+length(Del)+length(Move) =< Limit,
             map_size(Rows)+length(Add)-length(Del) =< Limit ->
    try
        Kept = maps:without(Del, Rows),
        true = map_size(Rows)-map_size(Kept) =:= length(Del),
        Updated = maps:from_list(Move),
        true = map_size(Updated) =:= length(Move),
        Moved = maps:fold(fun(K,M,Acc) ->
            {Id,_} = maps:get(K,Acc),
            true = Check(Id,M),
            Acc#{K := {Id,M}}
        end, Kept, Updated),
        {Next, Max} = lists:foldl(fun({K,Id,M},{Acc,H}) ->
            true = is_integer(K) andalso K > High andalso not is_map_key(K,Acc),
            true = Check(Id,M),
            {Acc#{K => {Id,M}}, max(K,H)}
        end, {Moved,High}, Add),
        {ok, R#replica{seen = Key, rows = Next, high = Max, until = Now+TTL}}
    catch _:_ -> {invalid, R} end;
patch(_, _, _, R) -> {invalid, R}.

-doc """
Read {Epoch, Entries}. Epoch is zero before the initial snapshot.
An elapsed lease always reads as an empty map, even before timer handling.
""".
-spec view(integer(), replica()) -> {non_neg_integer(), zev_tracker:entries()}.
view(Now, Replica) ->
    #replica{seen = {E,_}, rows = Rows} = expire(Now, Replica),
    {E, Rows}.

-doc """
Release expired rows while retaining the last accepted epoch and sequence.
Discard any downstream patch baselines that rely on the expired identities.
Run on the receiver's timer even when there is no incoming traffic.
A fresh snapshot can restore the sender's still-connected members.
""".
-spec expire(integer(), replica()) -> replica().
expire(Now, #replica{until = Until} = R) when is_integer(Now) ->
    case Until =:= none orelse Now < Until of
        true -> R;
        false -> R#replica{until = none, rows = #{}, high = 0}
    end.
