-module(zev_docs_export_tests).
-include_lib("eunit/include/eunit.hrl").
-export([browser/1]).

canonical_snippet_test() ->
    Source = filename:join(code:priv_dir(zev_docs), "docs/snippets/static_export.txt"),
    Directory = filename:join("_build", "static-snippet-" ++ integer_to_list(erlang:unique_integer([positive]))),
    File = filename:join(Directory, "fieldnotes_export.erl"),
    ok = filelib:ensure_dir(File),
    try
        {ok, _} = file:copy(Source, File),
        {ok, fieldnotes_export, Beam} = compile:file(File, [binary, warnings_as_errors]),
        {module, fieldnotes_export} = code:load_binary(fieldnotes_export, File, Beam),
        Output = filename:join(Directory, "public"),
        #{pages := Pages} = fieldnotes_export:build(Output),
        ?assertEqual(2, length(Pages)),
        ?assertEqual(ok, zev_static:validate(Output))
    after code:purge(fieldnotes_export), code:delete(fieldnotes_export), file:del_dir_r(Directory)
    end.

export_and_preview_test_() ->
    {timeout, 60, fun() ->
        lists:foreach(fun(Prefix) -> with_export(Prefix, fun(Directory, Manifest) ->
            ?assertEqual(length(zev_docs_catalog:catalog()), length(maps:get(pages, Manifest))),
            {ok, _} = application:ensure_all_started(inets),
            {Name, Port} = zev_docs_preview:start(Directory, Prefix, 0),
            try
                Base = "http://127.0.0.1:" ++ integer_to_list(Port),
                lists:foreach(fun(#{url := Url, file := File}) ->
                    {ok, Expected} = file:read_file(filename:join(Directory, binary_to_list(File))),
                    case filename:extension(File) of
                        <<".html">> -> ?assertEqual(nomatch, binary:match(Expected, <<"<form">>));
                        _ -> ok
                    end,
                    {ok, {{_, 200, _}, _, Expected}} = httpc:request(get,
                        {Base ++ binary_to_list(Url), []}, [], [{body_format, binary}])
                end, maps:get(pages, Manifest) ++ maps:get(assets, Manifest)),
                Root = Base ++ binary_to_list(Prefix),
                {ok, {{_, 308, _}, Headers, _}} = httpc:request(get,
                    {Root ++ "/docs/routing?q=one", []}, [{autoredirect, false}], []),
                ?assertEqual(binary_to_list(<<Prefix/binary, "/docs/routing/?q=one">>),
                    proplists:get_value("location", Headers)),
                {ok, {{_, 200, _}, _, <<>>}} = httpc:request(head,
                    {Root ++ "/docs/routing/", []}, [], [{body_format, binary}]),
                {ok, {{_, 404, _}, _, _}} = httpc:request(Root ++ "/members"),
                {ok, Html} = file:read_file(filename:join(Directory, "index.html")),
                ?assertNotEqual(nomatch, binary:match(Html, <<"/docs/local-examples/">>)),
                ?assertEqual(nomatch, binary:match(Html, <<"<form">>)),
                ?assertEqual(nomatch, binary:match(Html, <<"href=\"/members">>))
            after zev_cowboy:stop(Name)
            end
        end) end, [<<>>, <<"/zev">>])
    end}.

browser(Root) ->
    lists:foreach(fun(Prefix) -> with_export(Prefix, fun(Directory, _) ->
        {Name, Port} = zev_docs_preview:start(Directory, Prefix, 0),
        try
            Url = "http://127.0.0.1:" ++ integer_to_list(Port) ++ binary_to_list(Prefix) ++ "/",
            Label = case Prefix of <<>> -> "root"; _ -> "project" end,
            %% Keep this command/env in step with zev_tool_browser; docs has no tooling dependency.
            Env = [{"ZEV_TEST_LIFELINE", "1"}, {"NO_COLOR", "1"}, {"ZEV_TEST_BASE", Url}, {"DOCS_STATIC", "1"},
                {"DOCS_SCREENSHOTS", filename:join([Root, "_build/docs-export-review", Label])}],
            Program = case os:find_executable("deno") of
                false -> error(deno_not_found);
                Executable -> Executable
            end,
            Handle = open_port({spawn_executable, Program}, [exit_status, binary, stderr_to_stdout,
                {args, ["test", "--config", filename:join(Root, "tools/browser/deno.json"),
                    "--frozen", "-A", filename:join(Root, "tools/browser/docs_test.ts")]}, {env, Env}]),
            browser_output(Handle)
        after zev_cowboy:stop(Name)
        end
    end) end, [<<>>, <<"/zev">>]),
    io:put_chars("Static export and Ze'ev file-server browser checks passed.\n").

browser_output(Port) ->
    receive
        {Port, {data, Data}} -> io:put_chars(Data), browser_output(Port);
        {Port, {exit_status, 0}} -> ok;
        {Port, {exit_status, Status}} -> error({browser_check_failed, Status})
    after 180000 -> port_close(Port), error(browser_check_timeout)
    end.

with_export(Prefix, Fun) ->
    %% Browser and EUnit runs use separate VMs. Only clean up a directory
    %% this invocation created, and let the exporter create its own site.
    Work = filename:join("_build", "docs-export-test-" ++ integer_to_list(erlang:system_time(nanosecond))),
    ok = file:make_dir(Work),
    Directory = filename:join(Work, "site"),
    try
        Manifest = zev_docs_export:build(Directory, Prefix),
        Fun(Directory, Manifest)
    after file:del_dir_r(Work)
    end.
