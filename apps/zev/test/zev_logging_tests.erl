-module(zev_logging_tests).
-include_lib("eunit/include/eunit.hrl").
-export([adding_handler/1, removing_handler/1, log/2]).
adding_handler(Config) -> {ok, Config}.
removing_handler(_) -> ok.
log(#{msg := {report, #{event := Type} = Report}}, #{config := #{owner := Pid, ref := Ref}})
        when Type =:= zev_site_started; Type =:= zev_site_start_failed;
             Type =:= zev_request_completed ->
    Pid ! {Ref, Report}, ok;
log(_, _) -> ok.

startup_and_configuration_test() ->
    capture(fun(Ref) ->
        {ok, _} = zev:start(zev_test_hello_app, #{port => 0}),
        try
            Port = zev:port(zev_test_hello_app),
            Url = iolist_to_binary(["http://127.0.0.1:", integer_to_binary(Port)]),
            ?assertMatch(#{event := zev_site_started, application := zev_test_hello_app,
                port := Port, url := Url}, event(Ref)),
            ?assertMatch({error, _}, zev:start(zev_test_worker_app, #{port => Port})),
            no_event(Ref)
        after zev:stop(zev_test_hello_app) end,
        {ok, _} = zev:start(zev_test_hello_app, #{port => 0, startup_log => false}),
        try no_event(Ref) after zev:stop(zev_test_hello_app) end,
        App = zev:compile(zev_test_hello_app, #{port => 0, request_log => false}),
        zev_web:handle(App, zev_web:request(get, <<"/">>)),
        no_event(Ref),
        Logged = zev:compile(zev_test_hello_app, #{port => 0, request_log => #{level => warning}}),
        no_event(Ref),
        zev_web:handle(Logged, zev_web:request(get, <<"/">>)),
        ?assertMatch(#{event := zev_request_completed, status := 200}, event(Ref)),
        ?assertError({invalid_option, config, startup_log, expected_boolean}, zev:config(zev_test_hello_app, #{startup_log => no})),
        ?assertError({invalid_option, config, request_log, expected_boolean_or_map}, zev:config(zev_test_hello_app, #{request_log => no})),
        ?assertError({invalid_option, request_log, options, {unknown_keys, [typo]}}, zev:config(zev_test_hello_app, #{request_log => #{typo => true}}))
    end).

urls_test() ->
    ?assertEqual(<<"http://127.0.0.1:8080">>, zev_startup:url({0,0,0,0}, 8080)),
    ?assertEqual(<<"http://[::1]:8080">>, zev_startup:url({0,0,0,0,0,0,0,0}, 8080)),
    ?assertEqual(<<"http://[::1]:8080">>, zev_startup:url({0,0,0,0,0,0,0,1}, 8080)),
    ?assertEqual(<<"http://192.0.2.1:80">>, zev_startup:url({192,0,2,1}, 80)).

startup_failure_diagnostic_test() ->
    capture(fun(Ref) ->
        ?assertMatch({error, _}, zev:start(zev_test_hello_app,
            #{static => #{prefix => <<"/">>}})),
        Report = event(Ref),
        ?assertMatch(#{event := zev_site_start_failed,
            application := zev_test_hello_app,
            class := error,
            reason := {invalid_option, config, static_prefix, expected_path_prefix}}, Report),
        {"~ts", [Message]} = zev_errors:format_report(Report),
        ?assertNotEqual(nomatch, binary:match(Message, <<"Configuration key static.prefix">>)),
        ?assertNotEqual(nomatch, binary:match(Message, <<"Replace the value">>))
    end).

resource_failure_diagnostic_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-startup-diagnostic-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Path = filename:join(Root, "bad name.css"),
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, <<"body {}">>),
    try capture(fun(Ref) ->
        Result = zev:start(zev_test_hello_app,
            #{port => 0, views => false, static => #{directory => Root, public_directory => false}}),
        ?assertMatch({error, _}, Result),
        Report = event(Ref),
        ?assertMatch(#{event := zev_site_start_failed, class := error,
            reason := {invalid_static_name, <<"bad name.css">>}}, Report),
        {"~ts", [Message]} = zev_errors:format_report(Report),
        ?assertNotEqual(nomatch, binary:match(Message, <<"bad name.css">>)),
        ?assertNotEqual(nomatch, binary:match(zev_errors:format(Result), <<"Rename the file">>)),
        ?assertEqual(undefined, zev_resources:whereis_name(zev_test_hello_app)),
        no_event(Ref)
    end)
    after file:del_dir_r(Root) end.

%% A template that cannot be loaded stops startup, and the diagnostic names its file.
template_failure_diagnostic_test_() ->
    Layout = {"layouts/site", ~"<main>{{{content}}}</main>"},
    [fun() -> template_failure(maps:from_list([Layout | Files]), Cause, Pieces) end ||
        {Files, Cause, Pieces} <- [
            {[{"team", ~"<ul>{{#data.members}}<li>{{name}}</li></ul>"}],
                {invalid_template, ~"team", {unclosed_section, ~"data.members"}},
                ["Template file: team.mustache", "no closing {{/data.members}}"]},
            %% The mistake is in the included file, not the page that includes it.
            {[{"page", ~"{{> components/card}}"}, {"components/card", ~"<b>{{name}</b>"}],
                {invalid_template, ~"components/card", unclosed_tag},
                ["Template file: components/card.mustache", "closing braces"]},
            {[{"team", ~"{{#data.members}}{{> components/card}}{{/data.members}}"}],
                {invalid_template, ~"team", {missing_partial, ~"components/card"}},
                ["Template file: team.mustache", "Includes: {{> components/card}}",
                    "Create components/card.mustache"]},
            {[{"team page", ~"text"}],
                {invalid_template_name, ~"team page"},
                ["Template file: team page.mustache", "Rename the file"]}
        ]].

template_failure(Files, Cause, Pieces) ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-template-diagnostic-" ++ integer_to_list(erlang:unique_integer([positive]))),
    maps:foreach(fun(Name, Source) ->
        File = filename:join(Root, Name ++ ".mustache"),
        ok = filelib:ensure_dir(File),
        ok = file:write_file(File, Source)
    end, Files),
    try capture(fun(Ref) ->
        Result = zev:start(zev_test_hello_app,
            #{port => 0, static => false, views => #{directory => Root}}),
        ?assertMatch({error, _}, Result),
        Report = event(Ref),
        ?assertMatch(#{event := zev_site_start_failed, class := error,
            reason := {renderer_prepare_failed, mustache, zev_mustache, Cause}}, Report),
        {"~ts", [Message]} = zev_errors:format_report(Report),
        [?assertNotEqual(nomatch, binary:match(Printed, unicode:characters_to_binary(Piece))) ||
            Printed <- [Message, zev_errors:format(Result)], Piece <- Pieces],
        ?assertEqual(nomatch, binary:match(Message, ~"unexpected exception")),
        ?assertEqual(undefined, zev_resources:whereis_name(zev_test_hello_app)),
        no_event(Ref)
    end)
    after file:del_dir_r(Root) end.

capture(Fun) ->
    Ref = make_ref(),
    ok = logger:add_handler(zev_bundle_capture, ?MODULE,
        #{level => all, config => #{owner => self(), ref => Ref}}),
    try Fun(Ref) after logger:remove_handler(zev_bundle_capture) end.
event(Ref) -> receive {Ref, Report} -> Report after 1000 -> error(missing_log) end.
no_event(Ref) -> receive {Ref, Report} -> error({unexpected_log, Report}) after 0 -> ok end.
