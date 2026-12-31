-module(zev_request_log_tests).
-include_lib("eunit/include/eunit.hrl").
-export([adding_handler/1, removing_handler/1, log/2]).
adding_handler(Config) -> {ok, Config}.
removing_handler(_) -> ok.
log(#{msg := {report, #{event := zev_request_completed}}} = Event,
        #{config := #{owner := Pid, ref := Ref}}) -> Pid ! {Ref, Event}, ok;
log(_, _) -> ok.

summaries_test() ->
    capture(fun(Ref) ->
        Routes = [{get, <<"/users/:id">>, fun(_) -> zev_http:text(<<"ok">>) end}],
        App = zev_web:compile(Routes, [zev_request_log:middleware()]),
        lists:foreach(fun({Method, Path, Status, Route}) ->
            ?assertMatch(#{status := Status}, zev_web:handle(App, zev_web:request(Method, Path,
                #{query_string => <<"secret-query">>, body => <<"secret-body">>,
                  headers => #{<<"authorization">> => <<"secret-header">>}}))),
            #{msg := {report, Report}, level := notice} = Event = event(Ref),
            ?assertMatch(#{status := Status, route := Route, duration_us := _}, Report),
            ?assert(maps:get(duration_us, Report) >= 0),
            ?assertEqual(nomatch, binary:match(term_to_binary(Event), <<"secret-">>)),
            {Fmt, Args} = zev_request_log:format(Report),
            ?assert(is_binary(iolist_to_binary(io_lib:format(Fmt, Args)))),
            no_event(Ref)
        end, [{get, <<"/users/secret-id">>, 200, <<"/users/:id">>},
            {head, <<"/users/secret-id">>, 200, <<"/users/:id">>},
            {post, <<"/users/secret-id">>, 405, unmatched},
            {options, <<"/users/secret-id">>, 204, unmatched},
            {get, <<"/secret-missing">>, 404, unmatched}])
    end).

failures_and_short_circuits_test() ->
    capture(fun(Ref) ->
        lists:foreach(fun({Handler, Extra, Status}) ->
            App = zev_web:compile([{get, <<"/">>, Handler}], [zev_request_log:middleware() | Extra]),
            ?assertMatch(#{status := Status}, zev_web:handle(App, zev_web:request(get, <<"/">>))),
            #{msg := {report, #{status := Status}}} = event(Ref),
            no_event(Ref)
        end, [
            {fun(_) -> error(<<"secret-error">>) end, [], 500},
            {fun(_) -> invalid end, [], 500},
            {fun(_) -> zev_http:text(500, <<"deliberate">>) end, [], 500},
            {fun(_) -> zev_http:text(<<"ok">>) end,
                [fun(_, _) -> zev_http:text(403, <<"denied">>) end], 403},
            {fun(_) -> error(<<"secret-error">>) end,
                [fun(Ctx, Next) -> try Next(Ctx) catch _:_ -> zev_http:text(422, <<"recovered">>) end end], 422}
        ])
    end).

level_and_options_test() ->
    capture(fun(Ref) ->
        App = zev_web:compile([], [zev_request_log:middleware(#{level => warning})]),
        zev_web:handle(App, zev_web:request(get, <<"/">>)),
        ?assertMatch(#{level := warning}, event(Ref)),
        ?assertError({invalid_option, request_log, level, expected_log_level}, zev_request_log:middleware(#{level => typo})),
        ?assertError({invalid_option, request_log, options, {unknown_keys, [typo]}}, zev_request_log:middleware(#{typo => true}))
    end).

capture(Fun) ->
    Ref = make_ref(),
    ok = logger:add_handler(zev_access_capture, ?MODULE,
        #{level => all, config => #{owner => self(), ref => Ref}}),
    try Fun(Ref) after logger:remove_handler(zev_access_capture) end.
event(Ref) -> receive {Ref, Event} -> Event after 1000 -> error(missing_summary) end.
no_event(Ref) -> receive {Ref, Event} -> error({unexpected_summary, Event}) after 0 -> ok end.
