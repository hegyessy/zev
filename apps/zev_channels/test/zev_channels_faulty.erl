%% A channel whose identity chooses where it fails. zev_channels_tests checks
%% what the owner sees and that no log event repeats the state or the reason.
-module(zev_channels_faulty).
-moduledoc false.
-behaviour(zev_channels).
-export([authorize/3, init/3, view/1, handle_request/2]).

-define(STATE, ~"STATE-MARKER").
-define(REASON, ~"REASON-MARKER").

%% The identity map chooses the behaviour: `fail` names the point that raises
%% with `class`, or `{returns, ...}` the callback that returns the wrong shape.
%% `options` replaces the init/3 options. `left` is the flag a leave command sets.
authorize(Identity, Topic, Action) ->
    Point = case Action of
        join -> {authorize, join};
        view -> {authorize, view, count(view_checks)};
        {request, _} -> {authorize, request}
    end,
    fail(Point, Identity, {Topic, Action}),
    case Action of
        {request, #{op := archive}} -> false;
        view -> not left(Identity);
        _ -> true
    end.

init(Identity, Topic, Params) ->
    fail(init, Identity, {Topic, Params}),
    State = {?STATE, Identity},
    case Identity of
        #{fail := {returns, init_error}} -> {error, ?REASON};
        #{fail := {returns, init}} -> {ok, State};
        #{options := Options} -> {ok, State, Options};
        _ -> {ok, State, #{signal => change}}
    end.

view({_, Identity} = State) ->
    N = count(views),
    fail({view, N}, Identity, State),
    case Identity of
        #{fail := {returns, view, N}} -> State;
        _ -> {#{views => N}, State}
    end.

handle_request(Request, {_, Identity} = State) ->
    fail(handle_request, Identity, {Request, State}),
    case {Request, Identity} of
        {_, #{fail := {returns, handle_request}}} -> {ok, State};
        {#{op := leave}, #{left := Left}} ->
            %% The committed write, which also removes the caller's own access.
            ok = atomics:put(Left, 1, 1),
            {ok, #{left => true}, State};
        _ -> {ok, #{}, State}
    end.

fail(Point, #{fail := Point} = Identity, Context) ->
    erlang:raise(maps:get(class, Identity, error), {?REASON, Identity, Context}, []);
fail(_, _, _) -> ok.

%% Callbacks run in the membership process, so its dictionary counts their calls.
count(Key) ->
    N = case get(Key) of undefined -> 1; Previous -> Previous + 1 end,
    put(Key, N),
    N.

left(#{left := Left}) -> atomics:get(Left, 1) =:= 1;
left(_) -> false.
