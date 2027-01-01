-module(zev_diagnostics_tests).
-include_lib("eunit/include/eunit.hrl").
-export([adding_handler/1, removing_handler/1, log/2, render/3, metadata/2]).

metadata(_, _) -> ~"secret-metadata".
render(_, _, _) -> error(unexpected_render).

metadata_diagnostic_test() ->
    capture(fun(Ref) ->
        View = zev_view:middleware(#{engine => test, engines => #{test => {?MODULE, #{}}}}),
        Handler = fun(Ctx) -> zev_view:template(Ctx, ~"test") end,
        App = zev_web:compile([{get, ~"/", Handler}], [View]),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, ~"/"))),
        #{msg := {report, Report}} = Event = event(Ref),
        ?assertMatch(#{callback := {?MODULE, metadata, 2}, kind := invalid_renderer_metadata}, Report),
        no_secrets(Event)
    end).

adding_handler(Config) -> {ok, Config}.
removing_handler(_) -> ok.
log(#{msg := {report, #{event := zev_request_failed}}} = Event, #{config := #{owner := Pid, ref := Ref}}) ->
    Pid ! {Ref, Event}, ok;
log(_, _) -> ok.

request_report_test() ->
    capture(fun(Ref) ->
        Request = zev_web:request(get, <<"/users/secret-user">>, #{body => <<"secret-body">>,
            query_string => <<"secret-query">>, headers => #{<<"authorization">> => <<"secret-token">>}}),
        App = zev_web:compile([{get, <<"/users/:id">>, fun(#{state := State}) -> maps:get(required, State) end}]),
        Response = zev_web:handle(App, Request),
        #{msg := {report, Report}} = Event = event(Ref),
        ?assertEqual(request, maps:get(zev_component, maps:get(meta, Event))),
        %% OTP's default terminal handler discards unrecognized custom domains.
        ?assertNot(maps:is_key(domain, maps:get(meta, Event))),
        ?assertMatch(#{status := 500, body := <<"Internal Server Error">>}, Response),
        ?assertEqual(maps:get(error_id, Report), maps:get(<<"x-zev-error-id">>, maps:get(headers, Response))),
        ?assertMatch(#{route := <<"/users/:id">>, method := <<"GET">>, stage := handler,
            kind := missing_map_key, class := error,
            location := #{file := <<"zev_diagnostics_tests.erl">>, line := _}}, Report),
        no_secrets(Event),
        {Format, Args} = zev_diagnostics:format(Report),
        Text = iolist_to_binary(io_lib:format(Format, Args)),
        contains(Text, <<"Check maps:get/2">>),
        ?assertEqual(nomatch, binary:match(Text, <<"secret-">>)),
        no_event(Ref)
    end).

exception_payloads_are_not_logged_test_() ->
    Handlers = [
        fun(#{request := R}) -> error({badmatch, R}) end,
        fun(#{request := R}) -> throw(R) end,
        fun(#{request := R}) -> exit(R) end,
        fun(#{state := State}) -> maps:get(<<"secret-key">>, State) end,
        fun(#{request := R}) -> zev_diagnostics_fixture:only_ok(R) end,
        fun(_) -> erlang:error(<<"secret-custom-error">>) end
    ],
    [fun() -> capture(fun(Ref) ->
        App = zev_web:compile([{get, <<"/">>, Handler}]),
        Response = zev_web:handle(App, zev_web:request(get, <<"/">>, #{body => <<"secret-body">>})),
        ?assertMatch(#{status := 500}, Response),
        no_secrets(event(Ref)),
        no_event(Ref)
    end) end || Handler <- Handlers].

option_diagnostics_are_useful_and_value_free_test() ->
    capture(fun(Ref) ->
        Handler = fun(_) -> zev_view:view(<<"page">>, #{<<"secret-option-key">> => <<"secret-value">>}) end,
        App = zev_web:compile([{get, <<"/">>, Handler}]),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, <<"/">>))),
        #{msg := {report, Report}} = Event = event(Ref),
        ?assertEqual(invalid_option, maps:get(kind, Report)),
        no_secrets(Event),
        {Format, Args} = zev_diagnostics:format(Report),
        Text = iolist_to_binary(io_lib:format(Format, Args)),
        contains(Text, <<"engine">>),
        ?assertEqual(nomatch, binary:match(Text, <<"secret-">>))
    end).

configuration_option_diagnostics_test_() ->
    Cases = [
        {{invalid_option, supabase, url, expected_https_origin}, [~"supabase.url", ~"HTTPS origin"]},
        {{invalid_option, supabase_sessions, {store, key}, expected_32_byte_key},
            [~"supabase_sessions.store.key", ~"32 random bytes"]},
        {{invalid_option, supabase_web, verify, {expected_function, 2}},
            [~"supabase_web.verify", ~"two-argument function"]},
        {{invalid_option, live, authorize, {expected_function, 1}},
            [~"live.authorize", ~"fun(Ctx)"]},
        {{invalid_option, ~"secret-scope", ~"secret-key", ~"secret-reason"},
            [~"An option is missing", ~"configuration guide"]},
        {{invalid_option, supabase, url, {expected_https_origin, ~"secret-payload"}},
            [~"An option is missing", ~"configuration guide"]},
        {{invalid_option, supabase_sessions, {store, ~"secret-key"}, expected_32_byte_key},
            [~"An option is missing", ~"configuration guide"]},
        {{invalid_option, supabase_web, options, {unknown_keys, [~"secret-key"]}},
            [~"An option is missing", ~"configuration guide"]},
        {{invalid_option, live, components, unknown_keys},
            [~"live.components", ~"module", ~"authorize"]},
        {{invalid_option, live, components, {unknown_keys, [~"secret-key"]}},
            [~"An option is missing", ~"configuration guide"]},
        {{invalid_option, live, authorize, {expected_function, ~"secret-arity"}},
            [~"An option is missing", ~"configuration guide"]}
    ],
    [fun() -> capture(fun(Ref) ->
        Handler = fun(_) -> error(Reason) end,
        App = zev_web:compile([{get, ~"/", Handler}]),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, ~"/"))),
        #{msg := {report, Report}} = Event = event(Ref),
        ?assertEqual(invalid_option, maps:get(kind, Report)),
        no_secrets(Event),
        {Format, Args} = zev_diagnostics:format(Report),
        Text = iolist_to_binary(io_lib:format(Format, Args)),
        [contains(Text, Part) || Part <- Expected],
        ?assertEqual(nomatch, binary:match(Text, ~"secret-"))
    end) end || {Reason, Expected} <- Cases].

unknown_asset_diagnostic_is_useful_and_value_free_test() ->
    capture(fun(Ref) ->
        Handler = fun(_) -> zev_diagnostics:stage(render,
            {zev_diagnostics_fixture, render, 1}, fun() -> error({unknown_asset, ~"secret-asset-name"}) end) end,
        App = zev_web:compile([{get, ~"/", Handler}]),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, ~"/"))),
        #{msg := {report, Report}} = Event = event(Ref),
        ?assertMatch(#{kind := unknown_asset, stage := render}, Report),
        no_secrets(Event),
        {Format, Args} = zev_diagnostics:format(Report),
        Text = iolist_to_binary(io_lib:format(Format, Args)),
        contains(Text, ~"Unknown asset"),
        contains(Text, ~"manifest alias"),
        contains(Text, ~"zev_assets:url/2"),
        ?assertEqual(nomatch, binary:match(Text, ~"secret-"))
    end).

page_stages_test_() ->
    [fun() -> capture(fun(Ref) ->
        App = page_app(Mode),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, <<"/page">>))),
        #{msg := {report, Report}} = Event = event(Ref),
        ?assertEqual(Stage, maps:get(stage, Report)),
        ?assertEqual(Kind, maps:get(kind, Report)),
        ?assertEqual({zev_diagnostics_fixture, get, 1}, maps:get(page, Report)),
        case Mode of
            binary_layout ->
                ?assertEqual({zev_view, template, 2}, maps:get(layout, Report)),
                ?assertEqual({zev_mustache, render, 3}, maps:get(callback, Report));
            invalid_layout -> contains(maps:get(hint, Report), ~"binary template");
            _ -> ok
        end,
        no_secrets(Event),
        {Format, Args} = zev_diagnostics:format(Report),
        contains(iolist_to_binary(io_lib:format(Format, Args)), <<"zev_diagnostics_fixture">>)
    end) end || {Mode, Stage, Kind} <- [
        {page, page, missing_map_key}, {render, render, missing_map_key},
        {template, template, unknown_template}, {layout, layout, missing_map_key},
        {invalid_layout, layout, invalid_option},
        {binary_layout, template, unknown_template}]].

missing_callback_test() ->
    capture(fun(Ref) ->
        App = zev_web:compile([{post, <<"/page">>, zev_view:page(zev_diagnostics_fixture)}]),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(post, <<"/page">>))),
        #{msg := {report, Report}} = event(Ref),
        ?assertMatch(#{kind := missing_callback, stage := page,
            callback := {zev_diagnostics_fixture, post, 1}}, Report)
    end).

explicit_action_diagnostics_name_the_selected_action_test() ->
    capture(fun(Ref) ->
        State = fun(Ctx, Next) -> Next(Ctx#{state => #{mode => page}}) end,
        App = zev_web:compile([{get, ~"/members", zev_view:page(zev_diagnostics_fixture, show)}], [State]),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, ~"/members"))),
        #{msg := {report, Report}} = event(Ref),
        ?assertMatch(#{stage := page, kind := missing_map_key,
            page := {zev_diagnostics_fixture, show, 1}}, Report)
    end).

middleware_and_validation_test() ->
    capture(fun(Ref) ->
        Failure = fun(_, _) -> error({badmatch, <<"secret-middleware">>}) end,
        App = zev_web:compile([], [Failure]),
        ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, <<"/secret-url">>))),
        #{msg := {report, Before}} = event(Ref),
        ?assertMatch(#{route := unmatched, stage := middleware}, Before),
        After = fun(Ctx, Next) -> Next(Ctx), error({badmatch, <<"secret-after">>}) end,
        Routes = [{get, <<"/ok">>, fun(_) -> zev_http:text(<<"ok">>) end}],
        zev_web:handle(zev_web:compile(Routes, [After]), zev_web:request(get, <<"/ok">>)),
        #{msg := {report, AfterReport}} = event(Ref),
        ?assertMatch(#{route := <<"/ok">>, stage := middleware}, AfterReport),
        Invalid = zev_web:compile([{get, <<"/bad">>, fun(_) -> unexpected end}]),
        zev_web:handle(Invalid, zev_web:request(get, <<"/bad">>)),
        #{msg := {report, InvalidReport}} = event(Ref),
        ?assertMatch(#{kind := invalid_response, stage := response_validation, route := <<"/bad">>}, InvalidReport)
    end).

metadata_restoration_and_nested_requests_test() ->
    Previous = logger:get_process_metadata(),
    try
        logger:set_process_metadata(#{test_marker => keep_me}),
        capture(fun(Ref) ->
            Inner = zev_web:compile([{get, <<"/inner">>, fun(_) -> error(secret) end}]),
            Outer = zev_web:compile([{get, <<"/outer">>, fun(_) ->
                zev_web:handle(Inner, zev_web:request(get, <<"/inner">>)),
                error(secret)
            end}]),
            zev_web:handle(Outer, zev_web:request(get, <<"/outer">>)),
            #{msg := {report, R1}} = event(Ref),
            #{msg := {report, R2}} = event(Ref),
            ?assertEqual(<<"/inner">>, maps:get(route, R1)),
            ?assertEqual(<<"/outer">>, maps:get(route, R2)),
            ?assertNotEqual(maps:get(error_id, R1), maps:get(error_id, R2)),
            ?assertEqual(#{test_marker => keep_me}, logger:get_process_metadata()),
            Ok = zev_web:compile([{get, <<"/">>, fun(_) -> zev_http:text(<<"ok">>) end}]),
            ?assertMatch(#{status := 200}, zev_web:handle(Ok, zev_web:request(get, <<"/">>))),
            ?assertEqual(#{test_marker => keep_me}, logger:get_process_metadata()),
            no_event(Ref),
            logger:unset_process_metadata(),
            zev_web:handle(Ok, zev_web:request(get, <<"/">>)),
            ?assertEqual(undefined, logger:get_process_metadata())
        end)
    after
        case Previous of undefined -> logger:unset_process_metadata(); _ -> logger:set_process_metadata(Previous) end
    end.

explicit_responses_are_not_crashes_test() ->
    capture(fun(Ref) ->
        App = zev_web:compile([{get, <<"/">>, fun(_) -> zev_http:text(500, <<"Deliberate response">>) end}]),
        #{headers := Headers} = zev_web:handle(App, zev_web:request(get, <<"/">>)),
        ?assertNot(maps:is_key(<<"x-zev-error-id">>, Headers)),
        zev_web:handle(App, zev_web:request(get, <<"/missing">>)),
        no_event(Ref)
    end).

recovered_page_error_does_not_mislabel_middleware_test() ->
    capture(fun(Ref) ->
        Recovery = fun(Ctx, Next) ->
            try Next(Ctx) catch error:_ -> recovered end,
            error({badmatch, <<"secret-second-error">>})
        end,
        State = fun(Ctx, Next) -> Next(zev_http:assign(mode, page, Ctx)) end,
        App = zev_web:compile([{get, <<"/page">>, zev_view:page(zev_diagnostics_fixture)}], [Recovery, State]),
        zev_web:handle(App, zev_web:request(get, <<"/page">>)),
        #{msg := {report, Report}} = event(Ref),
        ?assertMatch(#{stage := middleware, route := <<"/page">>, kind := pattern_mismatch}, Report),
        ?assertNot(maps:is_key(page, Report)),
        no_event(Ref)
    end).

page_app(Mode) ->
    State = fun(Ctx, Next) -> Next(zev_http:assign(mode, Mode, Ctx)) end,
    Layout = case Mode of
        layout -> zev_diagnostics_layout;
        binary_layout -> ~"secret-layout-name";
        _ -> false
    end,
    View = zev_view:middleware(#{engine => mustache, layout => Layout,
        engines => #{mustache => {zev_mustache, #{templates => #{}}}}}),
    zev_web:compile([{get, <<"/page">>, zev_view:page(zev_diagnostics_fixture)}], [State, View]).

capture(Fun) ->
    Ref = make_ref(),
    ok = logger:add_handler(zev_diagnostics_capture, ?MODULE,
        #{level => error, config => #{owner => self(), ref => Ref}}),
    try Fun(Ref) after logger:remove_handler(zev_diagnostics_capture) end.
event(Ref) -> receive {Ref, Event} -> Event after 1000 -> error(missing_diagnostic) end.
no_event(Ref) -> receive {Ref, Event} -> error({unexpected_diagnostic, Event}) after 0 -> ok end.
no_secrets(Event) -> ?assertEqual(nomatch, binary:match(term_to_binary(Event), <<"secret-">>)).
contains(Body, Text) -> ?assertNotEqual(nomatch, binary:match(Body, Text)).
