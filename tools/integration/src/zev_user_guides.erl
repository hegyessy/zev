-module(zev_user_guides).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = zev_tool_guide:fixture(Root, Work, "Guide Test"),
    zev_learning_journey:check(Root, Work, Env),
    Compatibility = filename:join(Work, "compatibility"),
    ok = file:make_dir(Compatibility),
    Configuration = filename:join(Compatibility, "fieldnotes"),
    run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", "fieldnotes"], Compatibility, Env),
    false = filelib:is_file(filename:join(Configuration, "src/fieldnotes_layout.erl")),
    [begin
        zev_tool_guide:copy_samples(Root, Configuration, [{Module, "src/fieldnotes.erl"}]),
        run([filename:join(Configuration, "bin/zev"), "build"], Configuration, Env),
        zev_tool_shell:run([filename:join(Configuration, "bin/zev"), "server", "--no-reload",
            "--port", integer_to_list(zev_tool_http:free_port())],
            [<<"fieldnotes">>], Configuration, Env, zev_tool_guide:expression(Root, Expression))
    end || {Module, Expression} <- [{"config_disabled_app", "config_reenable"}, {"config_engines_app", "config_replace_alias"}]],
    ct:pal("Passed: displayed configuration restores defaults and replaces renderer registrations while preserving other settings."),
    run([filename:join(Configuration, "bin/zev"), "generate", "page", "hello", "--path", "/hello/:name"],
        Configuration, Env),
    %% These independent routing and OTP contracts are useful beyond the
    %% beginner journey. Keep their original assertions in a separate consumer.
    zev_tool_guide:copy_samples(Root, Configuration, [
        {"routing_contract_tests", "test/fieldnotes_routing_tests.erl"},
        {"path_helpers", "src/fieldnotes_paths.erl"},
        {"path_helpers_tests", "test/fieldnotes_paths_tests.erl"},
        {"path_link_template", "priv/views/member_link.mustache"},
        {"api", "src/fieldnotes_api.erl"}, {"middleware", "src/fieldnotes_middleware.erl"},
        {"counter_worker", "src/fieldnotes_counter.erl"}, {"counter_tests", "test/fieldnotes_counter_tests.erl"}]),
    zev_tool_guide:copy_samples(Root, Configuration, [
        {"hello_page", "src/fieldnotes_hello_page.erl"},
        {"hello_template", "priv/views/hello.mustache"},
        {"test", "test/fieldnotes_hello_page_tests.erl"},
        {"errors_app", "src/fieldnotes.erl"},
        {"errors_page", "src/fieldnotes_error_page.erl"},
        {"errors_template", "priv/views/errors/request.mustache"},
        {"errors_tests", "test/fieldnotes_error_page_tests.erl"}]),
    run(["escript", filename:join(Root, "scripts/prepare_docs_tutorial"), "worker", Configuration], Configuration, Env),
    run([filename:join(Configuration, "bin/zev"), "test"], Configuration, Env),
    run([filename:join(Configuration, "bin/zev"), "build"], Configuration, Env),
    run(["erl", "-noshell", "-pa" | zev_tool_guide:paths(Configuration)] ++
        ["-eval", ~S'#{ip := {0,0,0,0}, views := #{layout := ~"layouts/site"}} = fieldnotes:config(), halt(0).'],
        Configuration, [{"BIND_IP", "0.0.0.0"} | Env]),
    ct:pal("Passed: canonical standalone error pages preserve the first-app hello journey, share the generated layout, preserve HTTP semantics and explicit JSON, and fall back safely."),
    Records = records(Root, Work, Env),
    Client = zev_tool_http:open(zev_user_guides),
    {RecordServer, RecordBase} = serve(Records, Env),
    try
        zev_tool_guide:serving(RecordServer, Client, RecordBase, "/members", <<"Ada Lovelace">>),
        ct:pal("~ts", [zev_tool_browser:run(Root, "user_guides_test.ts", ["-A"], Root,
            [{"ZEV_TEST_RECORDS", RecordBase} | Env], 90000)])
    after zev_tool_process:stop(RecordServer), zev_tool_http:close(Client) end,
    {Restart, Base} = serve(Records, Env),
    Probe = zev_tool_http:open(zev_user_guides_restart),
    try zev_tool_guide:serving(Restart, Probe, Base, "/members/1", <<"Browser Saved">>)
    after zev_tool_process:stop(Restart), zev_tool_http:close(Probe) end,
    ct:pal("Passed: acknowledged browser edit survives a separate runtime restart."),
    Reads = binary:replace(zev_tool_guide:expression(Root, "records_read"), <<".\n">>, <<",\n">>, [global]),
    setup(Root, Records, Env, ["{error, conflict} = begin ", Reads, " end"]),
    ct:pal("Passed: exact displayed read and competing-save expressions.")
end).

records(Root, Work, Env) ->
    Records = zev_tool_guide:generate(Root, Work, "recordnotes", zev_tool_guide:sample(Root, "records_dependencies"),
        "[kernel, stdlib, zev, zev_session, zev_csrf, zev_store, zev_sqlite]", Env),
    zev_tool_guide:copy_samples(Root, Records, [
        {"records_app", "src/recordnotes.erl"}, {"records_db", "src/recordnotes_db.erl"},
        {"records_model", "src/recordnotes_members.erl"}, {"records_member_page", "src/recordnotes_member_page.erl"},
        {"records_members_page", "src/recordnotes_members_page.erl"}, {"records_show", "priv/views/members/show.mustache"},
        {"records_index", "priv/views/members/index.mustache"}, {"records_team", "src/recordnotes_team.erl"},
        {"records_tests", "test/recordnotes_home_page_tests.erl"}]),
    run([filename:join(Records, "bin/zev"), "test"], Records, Env),
    false = filelib:is_dir(filename:join(Records, "data")),
    run([filename:join(Records, "bin/zev"), "build"], Records, Env),
    setup(Root, Records, Env, "ok = recordnotes_db:setup()"),
    true = filelib:is_file(filename:join(Records, "data/development.sqlite3")),
    setup(Root, Records, Env, "ok = recordnotes_db:setup()"),
    ct:pal("Passed: isolated records tests, repeatable setup, relationships, search, pagination and conflicts."),
    Records.

setup(Root, Records, Env, Expression) ->
    Args = string:lexemes(binary_to_list(string:trim(zev_tool_guide:sample(Root, "records_setup"))), " "),
    zev_tool_shell:run(Args, [~"zev_sqlite"], Records, Env, Expression).
serve(App, Env) ->
    Port = zev_tool_http:free_port(), Base = "http://127.0.0.1:" ++ integer_to_list(Port),
    Expression = lists:flatten(io_lib:format(
        "{ok, _} = application:ensure_all_started(zev), "
        "{ok, _} = application:ensure_all_started(zev_sqlite), "
        "{ok, _} = application:ensure_all_started(zev_csrf), {ok, _} = zev:start(recordnotes, "
        "#{port => ~p, request_log => false, sessions => #{store => memory, origin => ~tp, development_http => true}}), "
        "timer:sleep(infinity).", [Port, list_to_binary(Base)])),
    {zev_tool_guide:runtime(App, Expression, Env, Port), Base}.
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
