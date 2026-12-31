%% One owner-local read slot. No application, registry, callback or Live dependency.
-module(latest).
-moduledoc false.
-export([new/1, start/3, cancel/1, handle_info/2]).

-record(slot, {limit, jobs = [], current, pending}).

new(drain) -> #slot{limit = drain};
new(N) when N =:= 1; N =:= 2 -> #slot{limit = N}.

start(Fun, Timeout, Slot) when is_function(Fun, 0), is_integer(Timeout), Timeout > 0 ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    fill(Slot#slot{current = undefined, pending = {Fun, Deadline}}).

cancel(#slot{jobs = Jobs} = Slot) ->
    lists:foreach(fun read_guard:cancel/1, Jobs),
    Slot#slot{current = undefined, pending = undefined}.

handle_info({'DOWN', Ref, process, Pid, Reason}, #slot{jobs = Jobs, current = Current} = Slot) ->
    Job = {Pid, Ref},
    case lists:member(Job, Jobs) of
        false -> ignore;
        true when Job =:= Current ->
            {done, read_guard:outcome(Reason),
                Slot#slot{jobs = Jobs -- [Job], current = undefined}};
        true -> {pending, fill(Slot#slot{jobs = Jobs -- [Job]})}
    end;
handle_info(_, _) -> ignore.

fill(#slot{pending = undefined} = Slot) -> Slot;
%% A pooled borrower may need to return its lease normally. Keep only
%% the latest pending request and preserve its original deadline.
fill(#slot{jobs = [_], limit = drain} = Slot) -> Slot;
fill(#slot{jobs = Jobs, limit = N} = Slot) when is_integer(N), length(Jobs) >= N ->
    read_guard:cancel(hd(Jobs)),
    Slot;
fill(#slot{jobs = Jobs, pending = {Fun, Deadline}} = Slot) ->
    Job = read_guard:start(Fun, Deadline),
    Slot#slot{jobs = Jobs ++ [Job], current = Job, pending = undefined}.
