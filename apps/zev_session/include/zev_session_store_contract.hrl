%% Shared black-box contract for independently packaged session adapters.
tests(Start) -> [
    fixture(Start, #{}, fun lifecycle/1),
    fixture(Start, #{}, fun namespaces/1),
    fixture(Start, #{}, fun revoke_wins/1),
    fixture(Start, #{}, fun renewal_wins/1),
    fixture(Start, #{}, fun concurrent_writers/1),
    fixture(Start, #{}, fun stale_touch/1),
    fixture(Start, #{idle_timeout_ms => 200}, fun stale_touch_keeps_expiry/1),
    fixture(Start, #{}, fun(S) -> overlap(S, read, write, 200) end),
    fixture(Start, #{}, fun(S) -> overlap(S, write, write, 409) end),
    fixture(Start, #{}, fun(S) -> overlap(S, read, clear, 409) end),
    fixture(Start, #{}, fun(S) -> overlap(S, read, renew, 409) end),
    fixture(Start, #{}, fun(S) -> overlap(S, write, clear, 409) end),
    fixture(Start, #{}, fun(S) -> overlap(S, renew, clear, 409) end),
    fixture(Start, #{}, fun(S) -> overlap(S, clear, clear, 409) end),
    fixture(Start, #{}, fun(S) -> overlap(S, clear, renew, 409) end),
    fixture(Start, #{max_sessions => 1}, fun capacity/1),
    fixture(Start, #{max_data_bytes => 64}, fun size_limit/1),
    fixture(Start, #{idle_timeout_ms => 30}, fun idle_expiry/1),
    fixture(Start, #{idle_timeout_ms => 1000, absolute_timeout_ms => 300}, fun absolute_expiry/1)
].
fixture(Start, Options, Test) ->
    {setup, fun() -> Start(Options) end,
        fun({_, _, Cleanup}) -> Cleanup() end,
        fun(Store) -> ?_test(Test(Store)) end}.
call({Module, Ref, _}, Op) -> zev_session_store:call(Module, Ref, Op).
key(N) -> {<<"app">>, crypto:hash(sha256, integer_to_binary(N))}.
token() -> binary:encode_hex(crypto:strong_rand_bytes(32)).
create(Store, N) -> call(Store, {create, key(N), #{preference => blue}, token()}).

lifecycle(S) ->
    ?assertEqual(not_found, call(S, {load, key(1)})),
    {ok, #{version := 1, csrf := Token}} = create(S, 1),
    ?assertMatch({error, conflict}, create(S, 1)),
    ?assertMatch({ok, #{version := 1}}, call(S, {touch, key(1), 1})),
    ?assertMatch({ok, #{version := 2}}, call(S, {save, key(1), 1, #{preference => red}})),
    ?assertMatch({error, conflict}, call(S, {save, key(1), 1, #{preference => green}})),
    ?assertMatch({ok, #{data := #{preference := red}, csrf := Token}}, call(S, {load, key(1)})),
    ?assertEqual(ok, call(S, {revoke, key(1)})),
    ?assertEqual(not_found, call(S, {load, key(1)})).

namespaces(S) ->
    {_, Hash} = key(1), Other = {<<"other">>, Hash},
    {ok, _} = create(S, 1),
    ?assertEqual(not_found, call(S, {load, Other})),
    ?assertMatch({ok, _}, call(S, {create, Other, #{}, token()})),
    ok = call(S, {revoke, key(1)}),
    ?assertMatch({ok, _}, call(S, {load, Other})).

revoke_wins(S) ->
    {ok, _} = create(S, 1),
    ok = call(S, {revoke, key(1)}),
    lists:foreach(fun(Op) -> ?assertEqual({error, conflict}, call(S, Op)) end,
        [{touch, key(1), 1}, {save, key(1), 1, #{}}, {renew, key(1), 1, key(2), #{}, token()}]),
    ?assertEqual(not_found, call(S, {load, key(1)})),
    ?assertEqual(not_found, call(S, {load, key(2)})).

renewal_wins(S) ->
    {ok, #{csrf := Old}} = create(S, 1), New = token(),
    ?assertMatch({ok, #{data := #{identity := ada}, csrf := New}},
        call(S, {renew, key(1), 1, key(2), #{identity => ada}, New})),
    ?assertNotEqual(Old, New),
    ?assertEqual(not_found, call(S, {load, key(1)})),
    ?assertEqual({error, conflict}, call(S, {save, key(1), 1, #{}})),
    ?assertEqual({error, conflict}, call(S, {touch, key(1), 1})),
    ?assertEqual({error, conflict}, call(S, {revoke, key(1)})),
    ?assertMatch({ok, _}, call(S, {load, key(2)})).

concurrent_writers(S) ->
    {ok, _} = create(S, 1), Parent = self(), Tag = make_ref(),
    [spawn(fun() -> Parent ! {Tag, call(S, {save, key(1), 1, #{winner => N}})} end) || N <- lists:seq(1, 20)],
    Results = [receive {Tag, Result} -> Result after 2000 -> error(timeout) end || _ <- lists:seq(1, 20)],
    ?assertEqual(1, length([ok || {ok, _} <- Results])),
    ?assertEqual(19, length([ok || {error, conflict} <- Results])).

%% A reader's touch that lost to a save reports the saved session unchanged.
%% It fails only when the key itself is gone; a stale save always fails.
stale_touch(S) ->
    {ok, _} = create(S, 1),
    {ok, Saved} = call(S, {save, key(1), 1, #{preference => red}}),
    ?assertMatch(#{version := 2}, Saved),
    ?assertEqual({ok, Saved}, call(S, {touch, key(1), 1})),
    ?assertEqual({ok, Saved}, call(S, {load, key(1)})),
    ?assertEqual({error, conflict}, call(S, {save, key(1), 1, #{preference => green}})),
    ?assertEqual({error, conflict}, call(S, {renew, key(1), 1, key(2), #{}, token()})),
    ?assertEqual({ok, Saved}, call(S, {load, key(1)})),
    ok = call(S, {revoke, key(1)}),
    ?assertEqual({error, conflict}, call(S, {touch, key(1), 1})),
    ?assertEqual({error, conflict}, call(S, {touch, key(1), 2})).
stale_touch_keeps_expiry(S) ->
    {ok, _} = create(S, 1),
    {ok, _} = call(S, {save, key(1), 1, #{}}), timer:sleep(120),
    %% Delay can only expire the session sooner, so the result is not asserted.
    _ = call(S, {touch, key(1), 1}), timer:sleep(120),
    ?assertEqual(not_found, call(S, {load, key(1)})).

%% Two requests load the same session version. Early commits while Late is
%% still in its handler, then Late commits. Messages fix that order.
overlap(S, Late, Early, Status) ->
    Cookie = cookie(request(S, <<>>, effect(write, ~"first"))),
    Parent = self(),
    Slow = spawn_link(fun() -> Parent ! {self(), request(S, Cookie, fun(Ctx) ->
        Parent ! {self(), loaded},
        receive finish -> ok end,
        (effect(Late, ~"late"))(Ctx)
    end)} end),
    receive {Slow, loaded} -> ok after 5000 -> error(timeout) end,
    Won = request(S, Cookie, effect(Early, ~"early")),
    ?assertMatch(#{status := 200, body := ~"early"}, Won),
    Slow ! finish,
    Response = receive {Slow, #{status := _} = Reply} -> Reply after 5000 -> error(timeout) end,
    ?assertEqual(Status, maps:get(status, Response)),
    ?assertEqual(Status =:= 200, maps:get(body, Response) =:= ~"late"),
    %% In particular, a late logout cannot overwrite the winning cookie.
    ?assertNot(maps:is_key(cookies, Response)),
    %% Whatever Late returned, only Early's change is stored.
    Current = case Early of renew -> cookie(Won); _ -> Cookie end,
    Expected = case Early of clear -> undefined; _ -> ~"early" end,
    request(S, Current, fun(Ctx) ->
        ?assertEqual(Expected, zev_session:get(by, Ctx)),
        zev_http:text(~"checked")
    end),
    case {Late, Early} of
        {clear, renew} ->
            %% The user can explicitly sign out with the current cookie.
            Logout = request(S, Current, effect(clear, ~"confirmed")),
            ?assertMatch(#{status := 200, cookies := #{~"__Host-zev_app" := {<<>>, #{max_age := 0}}}}, Logout),
            request(S, Current, fun(Ctx) ->
                ?assertEqual(undefined, zev_session:get(by, Ctx)),
                zev_http:text(~"checked")
            end);
        _ -> ok
    end.

effect(read, Body) -> fun(_) -> zev_http:text(Body) end;
effect(write, Body) -> fun(_) -> zev_session:put(by, Body, zev_http:text(Body)) end;
effect(clear, Body) -> fun(_) -> zev_session:clear(zev_http:text(Body)) end;
effect(renew, Body) -> fun(_) -> zev_session:renew(#{by => Body}, zev_http:text(Body)) end.
request({Module, Ref, _}, Cookie, Handler) ->
    Middleware = zev_session:middleware(#{store => {Module, Ref}, namespace => ~"app",
        origin => ~"https://app.test"}),
    Middleware(#{request => #{method => ~"GET", headers => #{~"cookie" => Cookie}},
        state => #{}}, Handler).
cookie(#{cookies := #{~"__Host-zev_app" := {Id, _}}}) -> <<"__Host-zev_app=", Id/binary>>.

capacity(S) ->
    {ok, _} = create(S, 1),
    ?assertEqual({error, full}, create(S, 2)),
    ?assertMatch({ok, _}, call(S, {renew, key(1), 1, key(3), #{}, token()})),
    ?assertMatch({ok, _}, call(S, {load, key(3)})),
    ok = call(S, {revoke, key(3)}),
    ?assertMatch({ok, _}, create(S, 2)).
size_limit(S) ->
    {ok, _} = create(S, 1), Big = #{big => binary:copy(<<"x">>, 65)},
    ?assertEqual({error, too_large}, call(S, {save, key(1), 1, Big})),
    ?assertEqual({error, too_large}, call(S, {renew, key(1), 1, key(2), Big, token()})),
    ?assertMatch({ok, #{version := 1}}, call(S, {load, key(1)})),
    ?assertEqual(not_found, call(S, {load, key(2)})).
idle_expiry(S) ->
    [{ok, _} = create(S, N) || N <- lists:seq(1, 4)], timer:sleep(45),
    ?assertEqual({error, conflict}, call(S, {touch, key(1), 1})),
    ?assertEqual({error, conflict}, call(S, {save, key(2), 1, #{}})),
    ?assertEqual({error, conflict}, call(S, {renew, key(3), 1, key(5), #{}, token()})),
    ?assertEqual(not_found, call(S, {load, key(4)})).
absolute_expiry(S) ->
    {ok, _} = create(S, 1), timer:sleep(50),
    {ok, _} = call(S, {touch, key(1), 1}), timer:sleep(300),
    ?assertEqual(not_found, call(S, {load, key(1)})).
