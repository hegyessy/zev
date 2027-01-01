%% Experimental current-state streams: notifications invalidate a snapshot,
%% never carry an application payload or promise delivery of every change.
-module(zev_sse).
-moduledoc """
Experimental server-sent events from current application state.

`response/2,3` declares topics/snapshot. Cowboy subscribes before reading, sends
an initial snapshot, then rereads on coalesced `zev_events:publish/1` notifications
and heartbeats. Suppresses identical frames; heartbeats then send comments.
No history or `Last-Event-ID` replay; reconnections receive current state.
Starting `zev_web` starts `zev_channels`, which owns the notifier.

Callbacks run after middleware returns: fetch fresh state/authorization. HEAD
sends headers without callbacks. Payloads are UTF-8 data without HTML escaping;
format them for the consuming client.
""".
-compile(warn_missing_doc).
-export([response/2, response/3, validate/1, encode/2]).

-doc """
Builds a stream with `response/3` defaults; invokes no callbacks. See that function
for authorization and transport lifecycle.

`Topics`: 1..16 terms, each at most 256 bytes external size. `Snapshot`:
zero-argument function returning `close`, `{error, capacity}` or
`#{id => BinaryId, event => BinaryName, data => UTF8Iodata}`. ID/name: at most
256 bytes without CR/LF/NUL; name must be nonempty.
""".
-spec response([term()], fun(() -> close | {error, capacity} | map())) -> zev_http:response().
response(Topics, Snapshot) -> response(Topics, Snapshot, #{}).
-doc """
Builds/validates a 200 response with empty body and stream metadata.

Options/defaults: `authorize` (zero-argument predicate; default always `true`),
`unauthorized` (optional static event shaped as in `response/2`),
`heartbeat_ms` (10000, range 1..10000), `max_duration_ms` (300000, 1..300000),
`max_event_bytes` (65536, 1..16777216), `work_timeout_ms` (5000, positive).
Byte limit includes the encoded frame. Headers: `text/event-stream; charset=utf-8`
and `cache-control: no-store`. Invalid options raise
`{invalid_option, sse, Key, Reason}`.

Authorization must return `true` before each snapshot and again before a frame
is sent. A snapshot equal to the last frame sent is not sent again and gets no
second check, so an unchanged stream authorizes once per heartbeat. `false` sends
the configured denial event and closes, even before the initial snapshot.
A capacity refusal returns 429 before headers or closes an open stream. Initial
denial without an event, other initial errors and `close` return 503. After
headers, errors/`close` end the connection without denial events. A watchdog
bounds snapshot work/writes; duration limits and notifier failure also end streams.
Callbacks must tolerate repetition and recheck permissions themselves.
No callbacks/subscriptions run until the middleware chain returns.
""".
-spec response([term()], fun(() -> close | {error, capacity} | map()), map()) -> zev_http:response().
response(Topics, Snapshot, Options) ->
    zev_options:allowed(Options, [authorize, unauthorized, heartbeat_ms, max_duration_ms, max_event_bytes, work_timeout_ms], sse),
    Stream = maps:merge(#{topics => Topics, snapshot => Snapshot,
        authorize => fun() -> true end, heartbeat_ms => 10000,
        max_duration_ms => 300000, max_event_bytes => 65536, work_timeout_ms => 5000}, Options),
    zev_http:validate(#{status => 200, body => <<>>, stream => Stream,
        headers => #{<<"content-type">> => <<"text/event-stream; charset=utf-8">>,
            <<"cache-control">> => <<"no-store">>}}).

-doc false.
validate(#{status := 200, body := <<>>, headers := Headers, stream := Stream}) ->
    #{topics := Topics, snapshot := Snapshot, authorize := Authorize,
        heartbeat_ms := Heartbeat, max_duration_ms := Duration, max_event_bytes := Bytes} = Stream,
    true = is_list(Topics) andalso Topics =/= [] andalso length(Topics) =< 16,
    true = lists:all(fun(T) -> erlang:external_size(T) =< 256 end, Topics),
    true = is_function(Snapshot, 0),
    zev_options:require(is_function(Authorize, 0), sse, authorize, {expected_function, 0}),
    interval(heartbeat_ms, Heartbeat, 10000),
    interval(max_duration_ms, Duration, 300000),
    interval(max_event_bytes, Bytes, 16777216),
    WorkTimeout = maps:get(work_timeout_ms, Stream, 5000),
    zev_options:require(is_integer(WorkTimeout) andalso WorkTimeout > 0,
        sse, work_timeout_ms, expected_positive_integer),
    %% A denial is static application content, validated before streaming starts.
    case maps:find(unauthorized, Stream) of
        {ok, Event} ->
            try encode(Event, Bytes)
            catch error:_ -> error({invalid_option, sse, unauthorized, invalid_event}) end;
        error -> ok
    end,
    true = maps:get(<<"content-type">>, Headers) =:= <<"text/event-stream; charset=utf-8">>,
    false = maps:is_key(<<"content-encoding">>, Headers),
    ok;
validate(_) -> error(invalid_stream_response).

interval(Key, Value, Max) ->
    zev_options:require(is_integer(Value) andalso Value > 0 andalso Value =< Max,
        sse, Key, {expected_range, 1, Max}).

-doc false.
encode(#{id := Id, event := Event, data := Data}, Limit) ->
    true = line(Id) andalso line(Event) andalso byte_size(Event) > 0,
    true = iolist_size(Data) =< Limit,
    Binary = iolist_to_binary(Data),
    true = is_binary(unicode:characters_to_binary(Binary)),
    %% SSE recognizes CR, LF and CRLF as line endings. Prefix every data line.
    Lines = binary:split(binary:replace(binary:replace(Binary, <<"\r\n">>, <<"\n">>, [global]),
        <<"\r">>, <<"\n">>, [global]), <<"\n">>, [global]),
    Frame = iolist_to_binary([<<"id: ">>, Id, <<"\nevent: ">>, Event, <<"\n">>,
        [[<<"data: ">>, L, <<"\n">>] || L <- Lines], <<"\n">>]),
    true = byte_size(Frame) =< Limit,
    Frame.
line(B) when is_binary(B), byte_size(B) =< 256 ->
    is_binary(unicode:characters_to_binary(B)) andalso
        binary:match(B, [<<"\r">>, <<"\n">>, <<0>>]) =:= nomatch;
line(_) -> false.
