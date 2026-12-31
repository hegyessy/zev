-module(zev_relay).
-moduledoc """
Tell another server which topics need a fresh read.

Keep one relay per peer in the process that owns the connection. After
committing a change, mark its topic. Repeated marks combine. At most one
batch waits for acknowledgement, so even a slow peer costs one set of
changed topics, bounded by the list you configured.

Try this in an Erlang shell with `zev_relay` on the code path. A board
changes again while the first notification is on its way.

```erlang
R0 = zev_relay:new([board, scores]),
{ok, R1} = zev_relay:mark(board, R0),
{send, 1, [board], R2} = zev_relay:take(R1),
{ok, R3} = zev_relay:mark(board, R2),
idle = zev_relay:take(R3),
{ok, R4} = zev_relay:ack(1, R3),
{send, 2, [board], R5} = zev_relay:take(R4).
```

Keep each returned relay, including marks made while a batch is in flight.
Your application sends the batch ID and topics over its own transport.
It can attach a current version for each topic at send time. On receipt,
authenticate the peer, check the topics, arrange a local refresh and
acknowledge the batch. For example, `zev_events:publish/1` can wake local
subscribers that read the latest committed data.

On connection loss or acknowledgement timeout, retire the old connection
and resync on the new one. Accept messages only from the current connection.
IDs start over if the owning process creates a fresh relay. An acknowledgement
releases the next batch. It cannot prove that each reader saw every change.
Reconcile with the source separately if a missed notification matters.

Uses only Erlang data. No worker, network service or application startup
is required.
""".
-compile(warn_missing_doc).
-export([new/1, mark/2, ready/1, take/1, ack/2, resync/1, pending/1]).
-export_type([relay/0]).

-record(relay, {
    topics :: map(),
    dirty = #{} :: map(),
    id = 0 :: non_neg_integer(),
    pending = false :: boolean()
}).

-doc "Outgoing notification state for one peer.".
-opaque relay() :: #relay{}.

-doc """
Create an idle relay. Only the configured topics can be marked.
Topics use exact equality. For example, `1` and `1.0` are distinct.
Use `resync/1` if the peer needs an initial refresh.
""".
-spec new([term()]) -> relay().
new(Topics) -> #relay{topics = maps:from_keys(Topics, true)}.

-doc "Remember a change for the next batch, even while waiting for an acknowledgement.".
-spec mark(term(), relay()) -> {ok, relay()} | {error, unknown_topic}.
mark(Topic, #relay{topics = Topics, dirty = Dirty} = Relay) ->
    case is_map_key(Topic, Topics) of
        true -> {ok, Relay#relay{dirty = Dirty#{Topic => true}}};
        false -> {error, unknown_topic}
    end.

-doc "Return true when a call to `take/1` will produce a batch.".
-spec ready(relay()) -> boolean().
ready(#relay{dirty = Dirty, pending = Pending}) ->
    not Pending andalso map_size(Dirty) > 0.

-doc """
Take all marked topics once in ordered map key order. IDs start at 1 and
increase with every batch. Keep the new state before sending. If there are
no changes or an earlier batch is still pending, `idle` leaves state unchanged.
""".
-spec take(relay()) -> {send, pos_integer(), [term()], relay()} | idle.
take(#relay{dirty = Dirty, id = Last} = Relay) ->
    case ready(Relay) of
        true ->
            Topics = [Topic || Topic := _ <- maps:iterator(Dirty, ordered)],
            Id = Last + 1,
            {send, Id, Topics, Relay#relay{dirty = #{}, id = Id, pending = true}};
        false -> idle
    end.

-doc """
Release the pending batch only for its exact integer ID. On `stale`, keep
the existing relay. On success, call `take/1` again to send any later changes.
""".
-spec ack(term(), relay()) -> {ok, relay()} | stale.
ack(Id, #relay{id = Id, pending = true} = Relay) -> {ok, Relay#relay{pending = false}};
ack(_, _) -> stale.

-doc """
Abandon the outstanding batch and mark every configured topic for refresh.
The next batch gets a new ID, so a late acknowledgement cannot release it.
""".
-spec resync(relay()) -> relay().
resync(#relay{topics = Topics} = Relay) -> Relay#relay{dirty = Topics, pending = false}.

-doc "Return true while a batch is awaiting acknowledgement.".
-spec pending(relay()) -> boolean().
pending(#relay{pending = Pending}) -> Pending.
