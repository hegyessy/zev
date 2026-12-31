-module(zev_batch).
-moduledoc """
Group notifications of changes to a shared view in one Erlang process.

For example, a dashboard can count every reading as it arrives and tell
readers to refresh once per 20 ms window. Store `new(20)` in the process
state. Use `new(mailbox)` instead to group work already waiting for the
process without setting a timer. Call `mark/1` after each update and pass
`{timeout, Ref, zev_batch}` messages to
`handle_info/2`. Both return an action and the next batch. Keep the next
batch in the same process, even when the action is `wait`.

On `flush`, notify readers of the current state. You choose how to do
that, for example by calling `zev_events:publish/1` or sending a message
directly. The batch holds no data or history. Keep any set of changed
keys in your own state and clear it when you flush.

Uses only Erlang messages and timers. No application or separate worker needs to run.
""".
-compile(warn_missing_doc).
-export([new/1, new/2, mark/1, handle_info/2]).
-export_type([batch/0]).

-doc "The first change after idle can wait for the deadline or flush immediately.".
-type mode() :: trailing | leading.
-doc "One process's notification window.".
-opaque batch() :: {non_neg_integer() | mailbox, mode(), idle | {reference(), clean | dirty}}.

-doc """
Create a trailing window in milliseconds or choose `mailbox`.
Zero flushes every change immediately.

With `mailbox`, the first mark sends one message to the calling process.
In an ordinary `gen_server`, work already queued runs before that message.
Further marks share the pending flush. There is no timer or rate limit.
An idle server flushes on its next message turn. A busy one may take longer.
Use this for replaceable views. Reply to each command separately.
""".
-spec new(non_neg_integer() | mailbox) -> batch().
new(mailbox) -> {mailbox, trailing, idle};
new(Milliseconds) -> new(Milliseconds, trailing).

-doc """
Choose when to announce the first change after an idle period.

* `trailing` waits until the window ends and flushes once.
* `leading` flushes immediately. If more changes arrive, flush again at
  the end of the window and start another window. A quiet window ends
  without another flush.

The interval must fit an Erlang timer. With either mode, further changes
leave the current deadline in place.
""".
-spec new(non_neg_integer(), mode()) -> batch().
new(Ms, Mode) when is_integer(Ms), Ms >= 0, Mode =:= trailing orelse Mode =:= leading ->
    {Ms, Mode, idle}.

-doc "Record a change. Keep the returned batch on both `wait` and `flush`.".
-spec mark(batch()) -> {flush | wait, batch()}.
mark({0, _, idle} = Batch) -> {flush, Batch};
mark({Window, trailing, idle}) -> {wait, arm(Window, trailing, dirty)};
mark({Ms, leading, idle}) -> {flush, arm(Ms, leading, clean)};
mark({Ms, leading, {Ref, clean}}) -> {wait, {Ms, leading, {Ref, dirty}}};
mark({_, _, {_, dirty}} = Batch) -> {wait, Batch}.

arm(mailbox, trailing, dirty) ->
    Ref = make_ref(),
    self() ! {timeout, Ref, ?MODULE},
    {mailbox, trailing, {Ref, dirty}};
arm(Ms, Mode, Status) ->
    Ref = erlang:start_timer(Ms, self(), ?MODULE),
    {Ms, Mode, {Ref, Status}}.

-doc """
Handle a `{timeout, Ref, zev_batch}` message in the owning process.
Timers and mailbox batches use the same message. Pass it to every batch
in that process. Only a matching reference can flush. Unrelated messages
and stale references return `{wait, Batch}` unchanged.
""".
-spec handle_info(term(), batch()) -> {flush | wait, batch()}.
handle_info({timeout, Ref, ?MODULE}, {Window, trailing, {Ref, dirty}}) ->
    {flush, new(Window)};
handle_info({timeout, Ref, ?MODULE}, {Ms, leading, {Ref, dirty}}) ->
    {flush, arm(Ms, leading, clean)};
handle_info({timeout, Ref, ?MODULE}, {Ms, leading, {Ref, clean}}) ->
    {wait, new(Ms, leading)};
handle_info(_, Batch) -> {wait, Batch}.
