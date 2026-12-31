-module(zev_test_live).
-moduledoc """
Drive one Live component through the application's routes in EUnit.
Use a signed-in `zev_test` client for private pages. Each action reads the
event name from the current form and waits for the matching acknowledgement.

    zev_test_live:with_component(Client, ~"/books/42", ~"main", fun(Page, Mounted) ->
        200 = maps:get(status, Page),
        Fields = #{~"title" => ~"Invisible Cities"},
        {ok, Preview} = zev_test_live:change(Mounted, ~"editor", Fields),
        {ok, Saved} = zev_test_live:submit(Preview, ~"editor", Fields),
        zev_test_live:html(Saved)
    end).

Only the selected region connects. Use browser tests for interactions across
regions, focus, control defaults, draft recovery, uploads and navigation.
""".
-compile(warn_missing_doc).
-export([with_component/4, html/1, change/3, submit/3]).
-export_type([live/0]).

-doc "A connected render for use inside the current test callback.".
-opaque live() :: #{caller := pid(), owner := pid(), region := binary(), html := binary(),
    connection := binary(), instance := pos_integer(), seq := non_neg_integer(),
    version := non_neg_integer(), client := zev_test:client(), target := binary(),
    token := binary(), timeout := pos_integer(), monitor := reference()}.

-doc """
GET the page, then connect to the same path and query using its cookies
and CSRF token. Start the `zev_live` application first. `Fun(Page, Live)`
receives the original response and the first connected render. Returns the
callback result and closes the stream even on exceptions. Use the handle
only in the callback's process and pass each new render to the next action.
Invoke again for a fresh mount. A failed GET, connection, mount or acknowledgement raises.
""".
-spec with_component(zev_test:client(), binary(), binary(),
    fun((zev_http:response(), live()) -> T)) -> T.
with_component(Client, Target, Region, Fun) ->
    {#{status := 200} = Page, Next} = zev_test:get(Client, Target),
    Token = zev_test_form:token(zev_test:body(Page), Region),
    Request = #{target => Target, token => Token, client => Next, region => Region},
    Document = binary:encode_hex(crypto:strong_rand_bytes(16)),
    Connect = #{op => ~"connect", document => Document, regions => [Region]},
    {#{status := 200, stream := Stream}, Connected} = post(Request, Connect),
    Parent = self(),
    {Owner, Ref} = spawn_monitor(fun() -> stream(Parent, Region, Stream) end),
    try
        Live = Request#{client := Connected, caller => Parent, owner => Owner, monitor => Ref,
            timeout => maps:get(work_timeout_ms, Stream)},
        Fun(Page, read(Live, 0))
    after
        demonitor(Ref, [flush]),
        Closed = monitor(process, Owner),
        exit(Owner, kill),
        receive {'DOWN', Closed, process, Owner, _} -> ok end
    end.

-doc "Return this component's acknowledged HTML without its outer Live wrapper.".
-spec html(live()) -> binary().
html(#{html := Html}) -> Html.

-doc """
Run the selected form's `data-zev-change` event. Supply the desired text
fields each time. Values override enabled hidden inputs. The same HTML
limitations as `zev_test:form/2` apply. A rejected POST returns its status.
""".
-spec change(live(), binary(), map()) -> {ok, live()} | {error, integer()}.
change(Live, FormId, Fields) -> event(Live, FormId, ~"data-zev-change", Fields).

-doc """
Run the selected form's `data-zev-submit` event once. Supply fields as for
`change/3`. A successful history replacement returns `{replace, Path}`
without following it. Neither failure nor reconnection retries an event.
""".
-spec submit(live(), binary(), map()) -> {ok, live()} | {error, integer()} | {replace, binary()}.
submit(Live, FormId, Fields) -> event(Live, FormId, ~"data-zev-submit", Fields).

event(#{caller := Caller, owner := Owner, seq := Previous} = Live, FormId, Attribute, Fields) ->
    %% Reject misuse before a write can reach the application.
    case Caller =:= self() andalso is_process_alive(Owner) of
        true -> ok;
        false -> error(live_component_out_of_scope)
    end,
    #{event := Name, fields := Hidden} = zev_test_form:live(html(Live), FormId, Attribute),
    Seq = Previous + 1,
    Target = maps:with([connection, region, instance], Live),
    Input = Target#{op => ~"event", seq => Seq, event => Name, fields => maps:merge(Hidden, Fields)},
    case post(Live, Input) of
        {#{status := 204, headers := Headers}, Client} ->
            Next = read(Live#{client := Client}, Seq),
            case {Attribute, Headers} of
                {~"data-zev-submit", #{~"x-zev-replace" := Path}} -> {replace, Path};
                _ -> {ok, Next}
            end;
        {#{status := Status}, _} -> {error, Status}
    end.

post(#{client := Client, target := Target, token := Token}, #{op := Op} = Input) ->
    Accept = case Op of ~"connect" -> ~"text/event-stream"; ~"event" -> ~"application/json" end,
    Headers = #{~"origin" => zev_test:origin(Client), ~"accept" => Accept, ~"content-type" => ~"application/json",
        ~"x-zev-live" => ~"components", ~"x-csrf-token" => Token},
    zev_test:request(Client, post, Target, #{headers => Headers, body => iolist_to_binary(json:encode(Input))}).

%% The stream's snapshot cache, subscription and document belong to one
%% process. Keep test messages and application assertions in the caller.
stream(Parent, Region, #{topics := Topics} = Stream) ->
    process_flag(sensitive, true),
    monitor(process, Parent),
    {ok, Flag, Hub} = zev_events:subscribe(Topics),
    monitor(process, Hub),
    loop(Parent, Region, Stream, Flag, idle).

loop(Parent, Region, Stream, Flag, State) ->
    receive
        {'DOWN', _, process, _, _} -> ok;
        zev_events_changed ->
            zev_events:acknowledge(Flag),
            case State of
                idle -> loop(Parent, Region, Stream, Flag, idle);
                pending -> snapshot(Parent, Region, Stream, Flag)
            end;
        read -> snapshot(Parent, Region, Stream, Flag)
    end.

%% Event dispatch publishes the acknowledgement before returning. Mount
%% may still be pending. Subscribe before reading to avoid lost wakeups.
snapshot(Parent, Region, #{authorize := Allowed, snapshot := Snapshot,
        max_event_bytes := Limit} = Stream, Flag) ->
    true = Allowed(),
    #{event := ~"zev-render", data := Data} = Frame = Snapshot(),
    true = Allowed(),
    _ = zev_sse:encode(Frame, Limit),
    #{~"connection" := Id, ~"version" := Version, ~"regions" := #{Region := View}} =
        json:decode(iolist_to_binary(Data)),
    case View of
        #{~"pending" := true} -> loop(Parent, Region, Stream, Flag, pending);
        _ ->
            Parent ! {self(), Id, Version, View},
            loop(Parent, Region, Stream, Flag, idle)
    end.

read(#{owner := Owner, monitor := Ref, timeout := Timeout} = Live, Seq) ->
    Owner ! read,
    receive
        {Owner, Id, Version, #{~"instance" := Instance, ~"ack" := Seq} = View} ->
            case Live of
                _ when Seq =:= 0, Instance =:= 1 -> ok;
                #{connection := Id, instance := Instance, version := Old} when Version > Old -> ok;
                _ -> error(live_component_replaced)
            end,
            Live#{connection => Id, instance => Instance, version => Version,
                seq => Seq, html => patch(View, Live)};
        {Owner, _, _, _} -> error(live_render_not_acknowledged);
        {'DOWN', Ref, process, Owner, Reason} -> error({live_stream_failed, Reason})
    after Timeout -> error(live_render_timeout) end.

patch(#{~"ended" := true}, _) -> error(live_access_ended);
patch(#{~"failed" := true}, _) -> error(live_component_failed);
patch(#{~"html" := Html}, _) -> Html;
patch(#{~"base" := Base, ~"prefix" := P, ~"suffix" := S, ~"insert" := Insert},
      #{version := Base, html := Html}) ->
    %% Live deltas count Unicode code points, including supplementary characters.
    Points = unicode:characters_to_list(Html),
    N = length(Points),
    true = P + S =< N,
    unicode:characters_to_binary([lists:sublist(Points, P), Insert, lists:nthtail(N - S, Points)]);
patch(View, #{html := Html}) when map_size(View) =:= 2 -> Html.
