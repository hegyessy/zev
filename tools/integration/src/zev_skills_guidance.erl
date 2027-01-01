%% Execute the installed recipes in an independently generated consumer.
-module(zev_skills_guidance).
-export([check/3]).

check(Cli, Work, Env) ->
    run([Cli, "new", "fieldnotes"], Work, Env),
    App = filename:join(Work, "fieldnotes"),
    Skill = filename:join(App, ".agents/skills/zev-app"),
    run(["bin/zev", "generate", "page", "members/show", "--path", "/members/:id"], App, Env),
    [Route, Page, Test] = blocks(Skill, "pages.md", "erlang"),
    [Template] = blocks(Skill, "pages.md", "html"),
    ok = zev_tool_files:replace(filename:join(App, "src/fieldnotes.erl"),
        ~B|{get, <<"/members/:id">>, zev_view:page(fieldnotes_members_show_page)}|,
        string:trim(Route)),
    write(App, "src/fieldnotes_members_show_page.erl", Page),
    write(App, "priv/views/members/show.mustache", Template),
    write(App, "test/fieldnotes_members_show_page_tests.erl", Test),
    run(["bin/zev", "test"], App, Env),
    run(["bin/zev", "build"], App, Env),
    [HelpCommand] = blocks(Skill, "api-help.md", "sh"),
    run(["/bin/sh", "-c", unicode:characters_to_list(HelpCommand)], App, Env),
    native_help(App, Env),
    pipeline(Skill, App, Env),
    ct:pal("Passed: installed page recipe source, escaping, layout and missing-member response; "
        "targeted native function/type/callback help and source fallback from nested consumer dependencies; "
        "documented standalone rendering pipeline.").

pipeline(Skill, App, Env) ->
    [_, Snippet] = blocks(Skill, "html-and-libraries.md", "erlang"),
    Trimmed = string:trim(Snippet, trailing),
    Size = byte_size(Trimmed) - 1,
    <<Expression:Size/binary, ".">> = Trimmed,
    Evaluation = [~"ok = code:add_paths(filelib:wildcard(\"_build/default/lib/**/ebin\")),\n",
        Expression, ~",\n#{status := 200, body := Body} = Response,\n",
        ~"Bytes = iolist_to_binary(Body),\n",
        ~"true = binary:match(Bytes, ~\"Ada &amp; friends\") =/= nomatch,\n",
        ~"1 = length(binary:matches(Bytes, ~\"<!doctype html>\")), halt(0)."],
    run(["erl", "-noshell", "-eval", unicode:characters_to_list(Evaluation)], App, Env).

native_help(App, Env) ->
    Expression = ~"""
        ok = code:add_paths(filelib:wildcard("_build/default/lib/**/ebin")),
        HttpBeam = code:which(zev_http),
        true = is_list(HttpBeam),
        true = string:find(HttpBeam, "/lib/zev_http/ebin/") =/= nomatch,
        ok = c:h(zev_http, form, 1),
        ok = c:ht(zev_http, context, 0),
        ok = c:hcb(zev_page, render, 1),
        %% Check visibility independently of shell formatting or prose headings.
        {ok, {docs_v1, _, _, _, Public, _, Entries}} = code:get_doc(zev_http),
        true = is_map(Public),
        {{function, form, 1}, _, _, FormDoc, _} = lists:keyfind({function, form, 1}, 1, Entries),
        true = is_map(FormDoc),
        {{type, context, 0}, _, _, TypeDoc, _} = lists:keyfind({type, context, 0}, 1, Entries),
        true = is_map(TypeDoc),
        {ok, {docs_v1, _, _, _, _, _, Callbacks}} = code:get_doc(zev_page),
        {{callback, render, 1}, _, _, CallbackDoc, _} = lists:keyfind({callback, render, 1}, 1, Callbacks),
        true = is_map(CallbackDoc),
        {ok, {docs_v1, _, _, _, hidden, _, _}} = code:get_doc(zev_options),
        {error, function_missing} = c:h(zev_http, not_an_api, 0),
        {error, type_missing} = c:ht(zev_http, not_a_type, 0),
        {error, _} = c:hcb(zev_page, not_a_callback, 0),
        {error, non_existing} = code:get_doc(zev_not_installed),
        %% Matching source remains available when native help cannot answer.
        Source = filename:join([filename:dirname(HttpBeam), "..", "src", "zev_http.erl"]),
        %% Compile the packaged source and verify its API without assuming
        %% a particular spelling of the clause heads or argument patterns.
        {ok, zev_http, Stripped} = compile:file(Source, [binary, no_docs, no_debug_info]),
        {ok, {zev_http, [{exports, Exports}]}} = beam_lib:chunks(Stripped, [exports]),
        true = lists:member({form, 1}, Exports),
        true = lists:member({form, 2}, Exports),
        %% An older/stripped build needs that source fallback even for a real API.
        StrippedDir = "_build/native-help-stripped",
        StrippedBeam = filename:join(StrippedDir, "zev_http.beam"),
        ok = filelib:ensure_dir(StrippedBeam),
        ok = file:write_file(StrippedBeam, Stripped),
        true = code:add_patha(StrippedDir),
        {error, missing} = c:h(zev_http, form, 1),
        undefined = whereis(zev_sup),
        halt(0).
        """,
    run(["erl", "-noshell", "-eval", Expression], App, Env).

%% Read canonical fences without trimming module/template bytes. A changed
%% number of examples fails at the caller instead of silently dropping one.
blocks(Skill, Name, Language) ->
    Bytes = zev_tool_files:read(filename:join([Skill, "references", Name])),
    {match, Matches} = re:run(Bytes, ["(?m)^```", Language, "\\n([\\s\\S]*?)^```"],
        [global, {capture, [1], binary}]),
    [Block || [Block] <- Matches].

write(App, Rel, Bytes) -> zev_tool_files:write(filename:join(App, Rel), Bytes).
run(Args, Cwd, Env) -> zev_tool_distribution:run(Args, Cwd, Env, 180000).
