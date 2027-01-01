-module(zev_live_components_tests).
-behaviour(zev_live).
-include_lib("eunit/include/eunit.hrl").
-export([mount/1, handle_event/3, handle_info/2, outputs/1, render/1]).

row_capability_test() ->
    [with_book(fun(E) ->
        Marker = #{~"x-zev-live" => ~"components", ~"x-zev-rows" => Version},
        stream(E#{marker => Marker}, [~"notes"], fun(C) ->
            204 = event(C, ~"notes", 1, ~"list"),
            #{~"notes" := First} = views(C),
            ?assertNot(is_map_key(~"row_index", First)),
            204 = event(C, ~"notes", 2, ~"reverse"),
            #{~"notes" := Edit} = views(C),
            ?assertNot(is_map_key(~"row_index", Edit)),
            ?assertEqual(Version =:= ~"1", is_map_key(~"parts", Edit)),
            ?assertEqual(nomatch, binary:match(iolist_to_binary(json:encode(Edit)), ~"private-scope"))
        end)
    end) || Version <- [~"1", ~"unknown"]].

ordinary_form_and_failed_preview_test() -> with_book(fun(#{html := Html, app := App,
        token := Token, cookie := Cookie, log := Log} = E) ->
    ?assertMatch({_, _}, binary:match(Html, ~"<form method=\"post\">")),
    ?assertMatch({_, _}, binary:match(Html, ~"data-zev-region=\"date\"")),
    ?assertEqual(nomatch, binary:match(Html, ~"date for 42")),
    ?assertMatch({_, _}, binary:match(Html, ~"notes for 42")),
    ?assertNot(ets:member(Log, ~"date")),
    Headers = #{~"origin" => ~"https://app.test", ~"cookie" => Cookie,
        ~"content-type" => ~"application/x-www-form-urlencoded"},
    Body = <<"csrf=", Token/binary, "&title=Invisible+Cities">>,
    #{status := 200, body := Saved} = zev_web:handle(App,
        zev_web:request(post, ~"/books/42", #{headers => Headers, body => Body})),
    ?assertMatch({_, _}, binary:match(iolist_to_binary(Saved), ~"notes for 42")),
    stream(E, [~"date"], fun(C) ->
        ?assertMatch(#{~"date" := #{~"html" := ~"date for 42"}}, views(C)),
        ?assertNot(ets:member(Log, ~"notes")),
        Forged = (target(C, ~"date", ~"event"))#{region => ~"notes",
            seq => 1, event => ~"edit", fields => #{}},
        ?assertMatch(#{status := 400}, post(C, Forged)),
        ?assertEqual(204, event(C, ~"date", 1, ~"edit")),
        ?assertEqual(1, ets:lookup_element(Log, get, 2)),
        ?assertEqual(1, ets:lookup_element(Log, post, 2))
    end)
end).

orphaned_preview_still_times_out_test() ->
    Parent = self(),
    Check = fun(_) ->
        Parent ! {checking, self()},
        receive resume -> true end
    end,
    Limits = (zev_live_config:limits())#{callback_timeout_ms => 200},
    Spec = #{module => ?MODULE, authorize => Check},
    Caller = spawn(fun() -> zev_live_worker:preview(~"notes", Spec, #{}, Limits) end),
    receive {checking, Preview} ->
        exit(Caller, kill),
        down(Preview)
    after 1000 -> error(preview_not_started) end.

existing_post_uses_its_own_parameter_name_test() ->
    Get = fun(_) -> zev_http:text(~"Book") end,
    Post = fun(Ctx) -> zev_http:text(zev_http:param(~"book", Ctx)) end,
    Routes = zev_live:components(?MODULE, [
        {get, ~"/books/:id", Get}, {~"POST", ~"/books/:book", Post},
        {~"GET", ~"/books/new", Get}
    ]),
    ?assertEqual(4, length(zev_web:routes(Routes))),
    App = zev_web:compile(Routes),
    ?assertMatch(#{status := 200, body := ~"42"}, zev_web:handle(App, zev_web:request(post, ~"/books/42"))),
    ?assertMatch(#{status := 400}, zev_web:handle(App, zev_web:request(post, ~"/books/new"))).

get_only_route_preserves_middleware_test() -> with_book(fun(#{app := App, log := Log} = E) ->
    Headers = #{~"cookie" => maps:get(cookie, E)},
    #{status := 200, body := Body} = zev_web:handle(App, zev_web:request(get, ~"/card", #{headers => Headers})),
    ?assertMatch({_, _}, binary:match(iolist_to_binary(Body), ~"Wind and sand")),
    {match, [Id]} = re:run(iolist_to_binary(Body), ~B/data-zev-region="([^"]+)"/, [{capture, [1], binary}]),
    Card = E#{path => ~"/card"},
    ?assertMatch(#{status := 400}, post(Card#{marker => #{}}, #{op => ~"connect"})),
    stream(Card, [Id], fun(C) ->
        ?assertMatch(#{Id := #{~"html" := ~"Wind and sand"}}, views(C)),
        ?assertEqual(400, event(C, Id, 1, ~"edit")),
        ?assertMatch(#{Id := #{~"ack" := 0}}, views(C)),
        ?assertEqual(1, ets:lookup_element(Log, card, 2))
    end)
end).

declarations_csrf_and_connection_binding_test() -> with_book(fun(#{app := App} = E) ->
    lists:foreach(fun(Ids) ->
        ?assertMatch(#{status := 400}, post(E, connect(Ids)))
    end, [[], [~"date", ~"date"], [~"date", ~"undeclared"]]),
    ?assertMatch(#{status := 403}, post(E#{token => ~"wrong"}, connect([~"date"]))),
    BadOrigin = E#{marker => #{~"origin" => ~"https://other.test", ~"x-zev-live" => ~"components"}},
    ?assertMatch(#{status := 403}, post(BadOrigin, connect([~"date"]))),
    ?assertMatch(#{status := 400}, post(E#{marker => #{~"x-zev-live" => ~"typo"}}, #{})),
    Other = browser(App),
    stream(E, [~"date"], fun(C) ->
        ?assertEqual(403, event(C#{token => ~"wrong"}, ~"date", 1, ~"edit")),
        ?assertEqual(410, event(C#{path => ~"/books/43"}, ~"date", 1, ~"edit")),
        ?assertEqual(410, event(C#{query => ~"page=2"}, ~"date", 1, ~"edit")),
        ?assertEqual(410, event(maps:merge(C, Other), ~"date", 1, ~"edit")),
        ?assertEqual(204, event(C, ~"date", 1, ~"edit"))
    end)
end).

connected_inputs_follow_the_selected_source_test() ->
    with_book(#{watch => {~"notes", summary}}, fun(#{log := Log} = E) ->
        stream(E, [~"date"], fun(C) ->
            ?assertNot(ets:member(Log, ~"notes")),
            ?assertMatch(#{~"date" := #{~"html" := ~"date for 42"}}, views(C))
        end),
        stream(E, [~"date", ~"notes"], fun(C) ->
            Await = fun(Expected) ->
                ready(C, fun(#{views := #{~"date" := Date}}) ->
                    maps:get(~"html", Date, undefined) =:= Expected
                end)
            end,
            #{raw := #{data := Data}} = Await(~"Watching notes for 42"),
            ?assertEqual(nomatch, binary:match(iolist_to_binary(Data), ~"private")),
            ?assertEqual(204, event(C, ~"notes", 1, ~"edit")),
            Await(~"Watching edited"),
            ?assertEqual(403, event(C, ~"notes", 2, ~"revoke")),
            #{views := Views} = Await(~"No input"),
            ?assertMatch(#{~"date" := #{~"instance" := 1, ~"ack" := 0},
                ~"notes" := #{~"ended" := true}}, Views)
        end)
    end).

transport_timeout_and_lazy_mount_test() ->
    Previous = application:get_env(zev_live, limits),
    ok = application:set_env(zev_live, limits, #{callback_timeout_ms => 20000}),
    try with_book(fun(#{html := Html, log := Log} = E) ->
        ?assertMatch({_, _}, binary:match(Html, ~B/data-zev-timeout-ms="23000"/)),
        ?assertMatch(#{stream := _}, post(E, connect([~"notes"]))),
        ?assertNot(ets:member(Log, ~"notes")),
        stream(E, [~"notes"], fun(C) ->
            ?assertMatch(#{limits := #{~"transport_timeout_ms" := 23000}}, C)
        end)
    end)
    after
        case Previous of
            undefined -> application:unset_env(zev_live, limits);
            {ok, Limits} -> application:set_env(zev_live, limits, Limits)
        end
    end.

session_revocation_ends_the_stream_test() -> with_book(fun(E) ->
    stream(E, [~"date", ~"notes"], fun(#{stream := Stream} = C) ->
        #{authorize := Current, unauthorized := #{event := ~"zev-ended"}} = Stream,
        ?assert(Current()),
        ?assertMatch(#{status := 200}, post(C#{path => ~"/logout", marker => #{}}, #{})),
        ?assertNot(Current()),
        ?assertEqual(403, event(C, ~"date", 1, ~"edit")),
        ?assertEqual(403, event(C, ~"notes", 1, ~"edit"))
    end)
end).

replacement_is_scoped_to_the_document_test() -> with_book(fun(E) ->
    stream(E, [~"date"], fun(Old) ->
        A = worker(Old, ~"date"),
        stream(E#{query => ~"other"}, [~"date"], fun(Other) ->
            stream(E, [~"date"], fun(New) ->
                down(A),
                ?assertNotEqual(maps:get(connection, Old), maps:get(connection, New)),
                ?assertEqual(410, event(Old, ~"date", 1, ~"edit")),
                ?assertEqual(204, event(Other, ~"date", 1, ~"edit")),
                ?assertEqual(204, event(New, ~"date", 1, ~"edit"))
            end)
        end)
    end)
end).

invalid_events_do_not_consume_the_sequence_test() -> with_book(fun(#{log := Log} = E) ->
    stream(E, [~"date"], fun(C) ->
        Base = (target(C, ~"date", ~"event"))#{seq => 1, event => ~"test", fields => #{}},
        Bad = [Base#{event => ~"not an event"}, Base#{event => binary:copy(~"x", 129)},
            Base#{seq => 0}, Base#{seq => 9007199254740992}, Base#{seq => 1.0},
            Base#{instance => 0}, Base#{instance => 1.5}, maps:remove(instance, Base),
            Base#{fields => []}, Base#{fields => #{~"value" => 1}}, Base#{fields => #{<<>> => ~"x"}},
            Base#{extra => true}, (connect([~"date"]))#{document => binary:copy(~"x", 65)}],
        [?assertMatch(#{status := 400}, post(C, Input)) || Input <- Bad],
        Large = #{~"value" => binary:copy(~"x", 65537)},
        Many = maps:from_list([{integer_to_binary(N), <<>>} || N <- lists:seq(1, 257)]),
        [?assertMatch(#{status := 413}, post(C, Base#{fields => Fields})) || Fields <- [Large, Many]],
        ?assertNot(ets:member(Log, received)),
        Name = binary:encode_hex(crypto:strong_rand_bytes(12)),
        ?assertEqual(204, event(C, ~"date", 1, Name)),
        ?assertEqual({Name, #{}}, ets:lookup_element(Log, received, 2)),
        ?assertError(badarg, binary_to_existing_atom(Name, utf8))
    end)
end).

multipart_event_is_authenticated_and_bounded_test() -> with_book(fun(#{log := Log} = E) ->
    stream(E, [~"notes"], fun(C) ->
        Meta = (target(C, ~"notes", ~"event"))#{seq => 1, event => ~"upload"},
        Data = <<0, 255, 13, 10, "binary upload", 0>>,
        ?assertMatch(#{status := 403}, upload(C#{token => ~"wrong"}, Meta, Data)),
        ?assertMatch(#{status := 400}, upload(C, Meta#{fields => #{}}, Data)),
        ?assertMatch(#{status := 413}, upload(C, Meta, binary:copy(<<0>>, 524289))),
        ?assertNot(ets:member(Log, received)),
        ?assertMatch(#{status := 204}, upload(C, Meta, Data)),
        ?assertMatch({~"upload", #{~"file" := #{filename := ~"notes.bin", data := Data}}},
            ets:lookup_element(Log, received, 2)),
        ?assertMatch(#{~"notes" := #{~"ack" := 1}}, views(C))
    end)
end).

upload(C, Meta, Data) ->
    Body = iolist_to_binary([~"\r\n--book\r\nContent-Disposition: form-data; name=\"file\";",
        ~" filename=\"notes.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n",
        Data, ~"\r\n--book--\r\n"]),
    request(C, #{~"content-type" => ~"multipart/form-data; boundary=book",
        ~"x-zev-event" => iolist_to_binary(json:encode(Meta))}, Body).

independent_events_and_owner_cleanup_test() -> with_book(fun(#{log := Log} = E) ->
    {Date, Notes} = stream(E, [~"date", ~"notes"], fun(C) ->
        A = worker(C, ~"date"), B = worker(C, ~"notes"),
        ?assertNotEqual(A, B),
        Parent = self(),
        spawn_link(fun() -> Parent ! {result, event(C, ~"date", 1, ~"hold")} end),
        receive {waiting, A} -> ok after 1000 -> error(event_not_started) end,
        ?assertEqual(204, event(C, ~"notes", 1, ~"edit")),
        ?assertMatch(#{~"date" := #{~"ack" := 0},
            ~"notes" := #{~"ack" := 1, ~"html" := ~"edited"}}, views(C)),
        A ! resume,
        receive {result, Status} -> ?assertEqual(204, Status) after 1000 -> error(event_stuck) end,
        ?assertMatch(#{~"date" := #{~"ack" := 1}}, views(C)),
        ?assertEqual(409, event(C, ~"notes", 1, ~"edit")),
        ?assertEqual(409, event(C, ~"date", 3, ~"edit")),
        ?assertEqual(1, ets:lookup_element(Log, edits, 2)),
        {A, B}
    end),
    down(Date), down(Notes)
end).

coalesced_unicode_patches_ack_and_remount_test() -> with_book(fun(E) ->
    stream(E, [~"notes", ~"date"], fun(C) ->
        Padding = binary:copy(~"é🐺", 100),
        Old = <<Padding/binary, "old", Padding/binary>>,
        New = <<Padding/binary, "new", Padding/binary>>,
        Set = fun(Seq, Value) ->
            Input = (target(C, ~"notes", ~"event"))#{seq => Seq, event => ~"set",
                fields => #{~"value" => Value}},
            ?assertMatch(#{status := 204}, post(C, Input))
        end,
        Set(1, Old),
        #{frame := #{~"version" := Base, ~"regions" := First}} = read(C),
        #{~"notes" := #{~"instance" := I, ~"html" := Old}} = First,
        Set(2, ~"intermediate"),
        Set(3, New),
        #{frame := #{~"regions" := Patch} = Frame} = read(C),
        ?assertEqual(#{~"notes" => #{~"base" => Base, ~"instance" => I, ~"ack" => 3,
            ~"prefix" => 200, ~"suffix" => 200, ~"insert" => ~"new"}}, Patch),
        ?assertEqual(Frame, maps:get(frame, read(C))),
        Set(4, New),
        ?assertEqual(#{~"notes" => #{~"instance" => I, ~"ack" => 4}},
            maps:get(~"regions", maps:get(frame, read(C)))),
        ?assertMatch(#{status := 204}, post(C, target(C, ~"notes", ~"remount"))),
        Next = ready(C, fun(V) -> instance(V, ~"notes") > I end),
        ?assertMatch(#{~"notes" := #{~"ack" := 0, ~"html" := ~"notes for 42"}}, maps:get(views, Next))
    end)
end).

large_message_update_reaches_sse_test() -> with_book(fun(E) ->
    stream(E, [~"notes"], fun(C) ->
        Value = binary:copy(~"x", 100000),
        worker(C, ~"notes") ! {replace, Value},
        ?assertEqual(204, event(C, ~"notes", 1, ~"noop")),
        #{frame := #{~"regions" := #{~"notes" := #{~"html" := Value}}},
            raw := Raw, limits := #{~"frame_bytes" := Limit}} = read(C),
        Wire = zev_sse:encode(Raw, Limit),
        ?assert(byte_size(Wire) > 65536)
    end)
end).

crash_fences_stale_events_and_remounts_test() -> with_book(fun(E) ->
    stream(E, [~"date", ~"notes"], fun(C) ->
        A = worker(C, ~"date"), B = worker(C, ~"notes"),
        ?assertEqual(204, event(C, ~"notes", 1, ~"edit")),
        ?assertEqual(409, event(C, ~"date", 1, ~"crash")),
        down(A),
        Next = ready(C, fun(V) -> instance(V, ~"date") > instance(C, ~"date") end),
        ?assertEqual(409, event(C, ~"date", 1, ~"edit")),
        ?assertMatch(#{status := 204}, post(C, target(C, ~"date", ~"remount"))),
        ?assertEqual(204, event(Next, ~"date", 1, ~"edit")),
        ?assertEqual(204, event(Next, ~"notes", 2, ~"edit")),
        ?assertEqual(B, worker(C, ~"notes")),
        ?assertMatch(#{~"notes" := #{~"ack" := 2}, ~"date" := #{~"ack" := 1}}, views(C))
    end)
end).

slow_replacement_cannot_restart_forever_test_() -> {timeout, 12, fun() ->
    with_book(fun(#{log := Log} = E) ->
        stream(E, [~"date", ~"notes"], fun(C) ->
            ets:insert(Log, {stall, true}),
            exit(worker(C, ~"date"), kill),
            receive {mounting, Pid} ->
                Ref = monitor(process, Pid),
                ?assertEqual(204, event(C, ~"notes", 1, ~"edit")),
                ?assertMatch(#{~"date" := #{~"pending" := true},
                    ~"notes" := #{~"ack" := 1}}, views(C)),
                receive {'DOWN', Ref, process, Pid, _} -> ok
                after 7500 -> error(no_mount_timeout) end
            after 1000 -> error(no_remount) end,
            Failed = ready(C, fun(_) -> true end),
            ?assertMatch(#{~"date" := #{~"failed" := true}}, views(Failed)),
            ?assertMatch(#{status := 409}, post(Failed, target(Failed, ~"date", ~"remount"))),
            ?assertEqual(204, event(C, ~"notes", 2, ~"edit"))
        end)
    end)
end}.

unauthorized_preview_and_mount_test() -> with_book(fun(#{log := Log, app := App} = E) ->
    ets:insert(Log, {revoked, true}),
    #{html := Html} = browser(App),
    ?assertEqual(nomatch, binary:match(Html, ~"data-zev-region=\"notes\"")),
    stream(E, [~"date", ~"notes"], fun(C) ->
        ?assertNot(ets:member(Log, ~"notes")),
        assert_revoked(C)
    end)
end).

revoked_on_current_request_test() -> with_book(fun(#{log := Log} = E) ->
    stream(E, [~"date", ~"notes"], fun(C) ->
        Notes = worker(C, ~"notes"),
        Request = C#{marker => #{~"x-zev-live" => ~"components", ~"x-block-notes" => ~"yes"}},
        ?assertEqual(403, event(Request, ~"notes", 1, ~"edit")),
        down(Notes),
        ?assertNot(ets:member(Log, edits)),
        assert_revoked(C)
    end)
end).

replace_is_scoped_to_one_event_test() -> with_book(fun(#{log := Log} = E) ->
    stream(E, [~"notes"], fun(C) ->
        Request = (target(C, ~"notes", ~"event"))#{seq => 1, event => ~"delete", fields => #{}},
        ?assertMatch(#{status := 204, body := <<>>, headers :=
            #{~"x-zev-replace" := ~"/books?removed=42", ~"cache-control" := ~"no-store"}},
            post(C, Request)),
        #{raw := #{data := Data}, views := #{~"notes" := View}} = read(C),
        ?assertEqual(#{~"instance" => 1, ~"ack" => 1}, View),
        ?assertEqual(nomatch, binary:match(iolist_to_binary(Data), ~"/books?removed=42")),
        ?assertMatch(#{status := 409}, post(C, Request)),
        #{status := 204, headers := Headers} = post(C, target(C, ~"notes", ~"remount")),
        ?assertNot(maps:is_key(~"x-zev-replace", Headers)),
        Next = ready(C, fun(_) -> true end),
        ?assertEqual(2, instance(Next, ~"notes")),
        ?assertEqual(1, ets:lookup_element(Log, deletes, 2))
    end)
end).

replace_rejects_unsafe_targets_test() -> with_book(fun(E) ->
    stream(E, [~"notes"], fun(C) ->
        Bad = [<<>>, ~"books", ~"https://other.test/", ~"//other.test", ~"/\\other.test",
            ~"/\t/other.test", ~"/bad\r\nx-header: yes", ~"/a b", ~"/#anchor", ~"/café",
            binary:copy(~"/a", 1025)],
        [begin
            Request = (target(C, ~"notes", ~"event"))#{seq => Seq, event => ~"destination",
                fields => #{~"path" => Path}},
            #{status := 409, headers := Headers} = post(C, Request),
            ?assertNot(maps:is_key(~"x-zev-replace", Headers))
        end || {Seq, Path} <- lists:enumerate(Bad)],
        ?assertEqual(403, event(C, ~"notes", length(Bad) + 1, ~"revoke_and_leave"))
    end)
end).

revoked_during_event_test() -> with_book(fun(E) ->
    stream(E, [~"date", ~"notes"], fun(C) ->
        ?assertEqual(403, event(C, ~"notes", 1, ~"revoke")),
        assert_revoked(C)
    end)
end).

revoked_while_idle_test() -> with_book(fun(#{log := Log} = E) ->
    stream(E, [~"date", ~"notes"], fun(C) ->
        ets:insert(Log, {revoked, true}),
        down(worker(C, ~"notes")),
        assert_revoked(C)
    end)
end).

assert_revoked(#{log := Log} = C) ->
    #{~"notes" := View} = views(C),
    ?assertMatch(#{~"ended" := true}, View),
    ?assertNot(maps:is_key(~"html", View)),
    ets:delete(Log, revoked),
    ?assertEqual(403, event(C, ~"notes", 1, ~"edit")),
    ?assertEqual(204, event(C, ~"date", 1, ~"edit")).

aggregate_render_limit_is_local_test() -> with_book(fun(E) ->
    stream(E, [~"date", ~"notes"], fun(C) ->
        Notes = worker(C, ~"notes"),
        Notes ! fill_budget,
        down(Notes),
        ?assertMatch(#{~"notes" := #{~"failed" := true}}, views(C)),
        ?assertEqual(204, event(C, ~"date", 1, ~"edit"))
    end)
end).

%% The application records its own connected mounts and native route calls.
mount(#{live := #{connected := false, region := ~"date"}}) -> exit(self(), kill);
mount(#{live := #{connected := Connected, region := Id}, params := #{~"id" := Book},
        request := #{headers := Headers, body := <<>>}, state := #{log := Log} = State,
        zev_session := Session} = Ctx) ->
    false = maps:is_key(zev_live, Ctx),
    [snapshot] = maps:keys(Session),
    false = maps:is_key(form, State),
    false = maps:is_key(~"cookie", Headers),
    false = maps:is_key(~"authorization", Headers),
    case Connected andalso Id =:= ~"date" andalso ets:member(Log, stall) of
        true ->
            ets:info(Log, owner) ! {mounting, self()},
            receive resume -> ok end;
        false when Connected -> ets:insert(Log, {Id, self()});
        false -> ok
    end,
    {ok, {Log, <<Id/binary, " for ", Book/binary>>}}.

render({_, {rows, Numbers}}) ->
    zev_live:rows(~"private-scope", [{N, N} || N <- Numbers],
        fun(N) -> [integer_to_binary(N), binary:copy(~"x", 200)] end);
render({_, Html}) -> Html.
outputs({_, Html}) ->
    #{summary => {~"private", Html}, unused => binary:copy(~"x", 100000)}.
handle_event(~"list", _, {Log, _}) -> {ok, {Log, {rows, lists:seq(1, 20)}}};
handle_event(~"reverse", _, {Log, {rows, Rows}}) -> {ok, {Log, {rows, lists:reverse(Rows)}}};
handle_event(~"set", #{~"value" := Value}, {Log, _}) -> {ok, {Log, binary_to_list(Value)}};
handle_event(~"hold", _, {Log, _} = State) ->
    ets:info(Log, owner) ! {waiting, self()},
    receive resume -> {ok, State} end;
handle_event(~"allocate", _, {Log, _}) -> {ok, {Log, lists:seq(1, 200000)}};
handle_event(~"crash", _, _) -> exit(self(), kill);
handle_event(~"delete", _, {Log, _}) ->
    ets:update_counter(Log, deletes, 1, {deletes, 0}),
    {replace, ~"/books?removed=42"};
handle_event(~"destination", #{~"path" := Path}, _) -> {replace, Path};
handle_event(~"revoke_and_leave", _, {Log, _}) ->
    ets:insert(Log, {revoked, true}),
    {replace, ~"/books"};
handle_event(~"edit", _, {Log, _}) ->
    ets:update_counter(Log, edits, 1, {edits, 0}),
    {ok, {Log, ~"edited"}};
handle_event(~"revoke", _, {Log, _}) ->
    ets:insert(Log, {revoked, true}),
    {ok, {Log, ~"protected"}};
handle_event(Name, Fields, {Log, _} = State) ->
    ets:insert(Log, {received, {Name, Fields}}),
    {ok, State}.

handle_info({input, watch, {~"private", Value}}, {Log, _}) -> {ok, {Log, [~"Watching ", Value]}};
handle_info({input, watch, none}, {Log, _}) -> {ok, {Log, ~"No input"}};
handle_info({replace, Value}, {Log, _}) -> {ok, {Log, Value}};
handle_info(fill_budget, {Log, _}) -> {ok, {Log, binary:copy(~"x", 262144)}}.

with_book(Fun) -> with_book(#{}, Fun).
with_book(Inputs, Fun) ->
    {ok, _} = application:ensure_all_started(zev_live),
    {ok, Store} = zev_session_memory:start_link(#{}),
    Log = ets:new(book, [public]),
    Session = zev_session:middleware(#{store => {zev_session_memory, Store},
        namespace => ~"books", origin => ~"https://app.test"}),
    Assign = fun(Ctx, Next) -> Next(zev_http:assign(log, Log, Ctx)) end,
    MayRead = fun(#{state := #{log := Tab}, request := #{headers := Headers}}) ->
        not ets:member(Tab, revoked) andalso not maps:is_key(~"x-block-notes", Headers)
    end,
    Components = #{~"date" => #{module => ?MODULE, inputs => Inputs},
        ~"notes" => #{module => ?MODULE, authorize => MayRead}},
    Edit = fun(#{state := #{csrf := Token}} = Ctx) ->
        ets:update_counter(Log, get, 1, {get, 0}),
        zev_http:html([~B|<form method="post"><input type="hidden" name="csrf" value="|,
            Token, ~B|"><input name="title"></form>|, zev_live:component(Ctx, ~"date"),
            zev_live:component(Ctx, ~"notes")])
    end,
    Save = fun(#{state := #{form := #{~"title" := ~"Invisible Cities"}}} = Ctx) ->
        ets:update_counter(Log, post, 1, {post, 0}),
        zev_http:html(zev_live:component(Ctx, ~"notes"))
    end,
    Books = zev_live:components(Components, [{get, ~"/books/:id", Edit}, {post, ~"/books/:id", Save}]),
    Title = fun(Ctx, Next) -> Next(zev_http:assign(card, ~"Wind and sand", Ctx)) end,
    Render = fun(Ctx) ->
        ets:update_counter(Log, card, 1, {card, 0}),
        zev_http:html(zev_live:component(Ctx))
    end,
    Card = zev_live:components(zev_live_read_only_fixture,
        [{get, ~"/card", [Title], Render}]),
    Logout = {post, ~"/logout", fun(_) -> zev_session:clear(zev_http:text(~"Signed out")) end},
    App = zev_web:compile(zev_web:group([Session, zev_csrf:middleware(), Assign], [Logout | Books ++ Card])),
    try Fun((browser(App))#{app => App, log => Log})
    after gen_server:stop(Store), ets:delete(Log) end.

browser(App) ->
    #{status := 200, headers := #{~"cache-control" := ~"no-store"},
        body := Body, cookies := #{~"__Host-zev_books" := {Cookie, _}}} =
        zev_web:handle(App, zev_web:request(get, ~"/books/42")),
    Html = iolist_to_binary(Body),
    {match, [Token]} = re:run(Html, ~B/data-zev-csrf="([A-F0-9]+)"/, [{capture, [1], binary}]),
    #{html => Html, token => Token, cookie => <<"__Host-zev_books=", Cookie/binary>>}.

post(E, Input) ->
    request(E, #{~"content-type" => ~"application/json"}, iolist_to_binary(json:encode(Input))).

request(#{app := App, token := Token, cookie := Cookie} = E, Extra, Body) ->
    Headers = #{~"cookie" => Cookie, ~"origin" => ~"https://app.test", ~"x-csrf-token" => Token,
        ~"authorization" => ~"secret"},
    Marker = maps:get(marker, E, #{~"x-zev-live" => ~"components"}),
    zev_web:handle(App, zev_web:request(post, maps:get(path, E, ~"/books/42"),
        #{headers => maps:merge(maps:merge(Headers, Extra), Marker),
            query_string => maps:get(query, E, <<>>), body => Body})).

connect(Ids) -> #{op => ~"connect", document => ~"book", regions => Ids}.
worker(#{log := Log}, Id) -> ets:lookup_element(Log, Id, 2).
instance(#{views := Views}, Id) -> maps:get(~"instance", maps:get(Id, Views)).
target(#{connection := Conn} = C, Id, Op) ->
    #{op => Op, connection => Conn, region => Id, instance => instance(C, Id)}.
event(C, Id, Seq, Name) ->
    #{status := Status} = post(C, (target(C, Id, ~"event"))#{seq => Seq, event => Name, fields => #{}}),
    Status.

%% Keep each SSE cache in its stream process and remember the last update
%% for each component. Tests inspect patches directly on the wire.
stream(E, Ids, Fun) ->
    #{stream := #{snapshot := Snapshot} = Stream} = post(E, connect(Ids)),
    Owner = spawn_link(fun() -> loop(Snapshot, #{}) end),
    try
        First = read(E#{owner => Owner, stream => Stream}),
        #{frame := #{~"limits" := Limits}, views := Views} = First,
        ?assertEqual(lists:sort(Ids), lists:sort(maps:keys(Views))),
        Fun(ready(First#{limits => Limits}, fun(_) -> true end))
    after Owner ! stop end.

loop(Snapshot, Previous) ->
    receive
        {read, From} ->
            #{event := ~"zev-render", data := Data} = Raw = Snapshot(),
            #{~"regions" := Updates} = Frame = json:decode(iolist_to_binary(Data)),
            Views = maps:merge(Previous, Updates),
            From ! {self(), Frame, Views, Raw},
            loop(Snapshot, Views);
        stop -> ok
    end.

read(#{owner := Owner} = C) ->
    Owner ! {read, self()},
    receive {Owner, #{~"connection" := Conn} = Frame, Views, Raw} ->
        C#{connection => Conn, views => Views, frame => Frame, raw => Raw}
    after 1000 -> error(snapshot_timeout) end.
views(C) -> maps:get(views, read(C)).
ready(C, Check) -> ready(C, Check, 100).
ready(_, _, 0) -> error(mount_timeout);
ready(C, Check, N) ->
    Next = read(C),
    Pending = [Id || {Id, #{~"pending" := true}} <- maps:to_list(maps:get(views, Next))],
    case Pending =:= [] andalso Check(Next) of
        true -> Next;
        false -> timer:sleep(5), ready(C, Check, N - 1)
    end.

down(Pid) ->
    Ref = monitor(process, Pid),
    receive {'DOWN', Ref, process, Pid, _} -> ok after 2500 -> error(component_still_running) end.

capacity_race_and_content_type_test() ->
    Previous = application:get_env(zev_live, limits),
    application:stop(zev_live),
    application:set_env(zev_live, limits, #{max_connections => 1, max_heap_words => 100000}),
    try with_book(fun(E) ->
        ?assertMatch(#{status := 415}, request(E, #{}, ~"{}")),
        ?assertMatch(#{status := 415}, request(E, #{~"content-type" => ~"text/plain"}, ~"{}")),
        Other = (connect([~"notes"]))#{document => ~"second"},
        #{stream := #{snapshot := Racing}} = post(E, Other),
        stream(E, [~"notes"], fun(C) ->
            ?assertMatch(#{status := 429}, post(E, Other)),
            ?assertEqual({error, capacity}, Racing()),
            Worker = worker(C, ~"notes"),
            Ref = monitor(process, Worker),
            ?assertEqual(409, event(C, ~"notes", 1, ~"allocate")),
            receive {'DOWN', Ref, process, Worker, killed} -> ok
            after 2000 -> error(heap_limit_not_enforced) end
        end)
    end)
    after
        application:stop(zev_live),
        case Previous of
            undefined -> application:unset_env(zev_live, limits);
            {ok, Old} -> application:set_env(zev_live, limits, Old)
        end,
        {ok, _} = application:ensure_all_started(zev_live)
    end.
