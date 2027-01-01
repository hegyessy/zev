-module(zev_errors_tests).
-include_lib("eunit/include/eunit.hrl").

duplicate_path_test() ->
    try zev_router:compile([{~"GET", ~"/a/:id", first}, {~"GET", ~"/a/:name", second}]) of
        _ -> ?assert(false)
    catch error:{duplicate_route, ~"GET"} = Reason:Stack ->
        assert_contains(zev_errors:format({error, Reason, Stack}), ["GET", "/a/:name"])
    end.

static_name_diagnostic_test() ->
    Path = "/tmp/priv/example/_build/default/lib/app/priv/static/icons/bad name.css",
    Stack = [{zev_assets, load, 3, [{error_info, #{cause => Path}}]}],
    Message = zev_errors:format({error, {invalid_static_name, <<"icons/bad name.css">>}, Stack}),
    assert_contains(Message, [
        "could not start", "priv/static/icons/bad name.css", "^ \" \" is not allowed", "Rename the file",
        "/docs/static-assets/"
    ]).

static_name_path_form_diagnostic_test() ->
    Message = zev_errors:format({invalid_static_name, <<"icons//logo.svg">>}),
    assert_contains(Message, ["  Remove leading, trailing, or repeated '/'", "every path segment"]),
    ?assertEqual(nomatch, binary:match(Message, <<"\nRemove leading">>)).

static_size_diagnostic_test() ->
    Path = "/tmp/example/priv/static/movie.mp4",
    Context = #{path => Path, size => 768, remaining => 512},
    Stack = [{zev_assets, within_limit, 4, [{error_info, #{cause => Context}}]}],
    Message = zev_errors:format({error, {static_size_limit, 1024}, Stack}),
    assert_contains(Message, ["priv/static/movie.mp4", "Needed: 768 bytes", "Remaining: 512 bytes",
        "Total static.max_bytes: 1024 bytes", "Remove or shrink"]).

small_site_diagnostics_test() ->
    [assert_contains(zev_errors:format({json_file, homepage, ~"jobs.json", Cause}),
        ["homepage", "priv/jobs.json", Hint, "/docs/small-sites/"]) ||
        {Cause, Hint} <- [{enoent, "file exists"}, {invalid_json, "valid JSON"}]],
    assert_contains(zev_errors:format({invalid_option, config, error_handler, expected_error_templates}),
        ["error_handler", "404", "template names"]).

configuration_diagnostics_test() ->
    Unknown = zev_errors:format({invalid_option, views, options, {unknown_keys, [engin, layouts]}}),
    assert_contains(Unknown, ["views configuration", "engin", "layouts", "Correct the spelling"]),
    App = zev_errors:format({invalid_option, app, options, {unknown_keys, [prot]}}),
    assert_contains(App, ["Application config/0", "prot", "/docs/configuration/"]),
    WrongGroup = zev_errors:format({invalid_option, static, options, expected_map}),
    assert_contains(WrongGroup, ["static configuration", "Erlang map", "Replace the value"]),
    Invalid = zev_errors:format({invalid_option, config, static_prefix, expected_path_prefix}),
    assert_contains(Invalid, ["static.prefix", "<<\"/static\">>", "Supplied values are not printed"]),
    Range = zev_errors:format({invalid_option, config, port, {expected_integer_range, 0, 65535}}),
    assert_contains(Range, ["port", "0 through 65535", "/docs/configuration/"]).

credential_configuration_formatter_ignores_injected_payloads_test() ->
    Secret = ~"secret-injected-payload",
    Reasons = [
        {invalid_option, supabase, Secret, Secret},
        {invalid_option, supabase_sessions, {store, Secret}, {expected_function, Secret}},
        {invalid_option, supabase_web, options, {unknown_keys, [Secret]}},
        {invalid_option, live, components, {unknown_keys, [Secret]}},
        {invalid_option, live, module, {invalid_callbacks, Secret}},
        {invalid_option, live, authorize, #{token => Secret}}
    ],
    lists:foreach(fun(Reason) ->
        Message = zev_errors:format(Reason),
        assert_contains(Message, ["configuration", "Supplied values are not printed"]),
        ?assertEqual(nomatch, binary:match(Message, Secret))
    end, Reasons).

route_diagnostics_test() ->
    Path = zev_errors:format({invalid_route_path, <<"relative">>}),
    assert_contains(Path, ["route path is invalid", "relative", "absolute binary path"]),
    Duplicate = zev_errors:format({duplicate_route, <<"GET">>}),
    assert_contains(Duplicate, ["same method and path shape", "GET", "Parameter names"]),
    Parameter = zev_errors:format({invalid_parameter, <<"two-words">>}),
    assert_contains(Parameter, ["two-words", "letters, digits, and underscores"]),
    Method = zev_errors:format({invalid_method, <<"get">>}),
    assert_contains(Method, ["invalid HTTP method", "get", "uppercase binary"]),
    Shape = zev_errors:format({invalid_route, {get, <<"/">>}}),
    assert_contains(Shape, ["wrong shape", "{get,<<\"/\">>}", "{Method, Path, Handler}"]).

view_diagnostics_test() ->
    Page = zev_errors:format({missing_page_handler, fieldnotes_about_page}),
    assert_contains(Page, ["fieldnotes_about_page", "get/1", "render/1"]),
    Renderer = zev_errors:format({unknown_renderer, markdown}),
    assert_contains(Renderer, ["markdown", "views.engines", "/docs/markdown/"]),
    Template = zev_errors:format({unknown_template, <<"missing/card">>}),
    assert_contains(Template, ["missing/card", "views.directory", "allowlist"]),
    Callback = zev_errors:format({missing_callback, fieldnotes_layout, render, 1}),
    assert_contains(Callback, ["fieldnotes_layout:render/1", "Implement and export"]),
    Options = zev_errors:format({invalid_option, view, options, {unknown_keys, [layuot]}}),
    assert_contains(Options, ["Page or view options", "layuot", "/docs/views/"]),
    Prepare = zev_errors:format(
        {renderer_prepare_failed, markdown, fieldnotes_markdown, invalid_extension}),
    assert_contains(Prepare, ["markdown", "fieldnotes_markdown", "invalid_extension", "Fix the named renderer", "/docs/templates/"]).

template_load_diagnostics_test() ->
    Unclosed = zev_errors:format({invalid_template, ~"members/show", {unclosed_section, ~"data.members"}}),
    assert_contains(Unclosed, ["syntax error", "Template file: members/show.mustache",
        "no closing {{/data.members}}", "/docs/templates/"]),
    Crossed = zev_errors:format({invalid_template, ~"team", {unexpected_section_end, ~"data.team"}}),
    assert_contains(Crossed, ["team.mustache", "{{/data.team}} does not close"]),
    Tag = zev_errors:format({invalid_template, ~"team", unclosed_tag}),
    assert_contains(Tag, ["team.mustache", "missing its closing braces"]),
    Delimiters = zev_errors:format({invalid_template, ~"team", invalid_delimiters}),
    assert_contains(Delimiters, ["team.mustache", "{{=...=}}"]),
    Partial = zev_errors:format({invalid_template, ~"team", {missing_partial, ~"components/card"}}),
    assert_contains(Partial, ["was not loaded", "Template file: team.mustache",
        "Includes: {{> components/card}}", "Create components/card.mustache", "/docs/components/"]),
    Unreadable = zev_errors:format({template_file, ~"layouts/site", eacces}),
    assert_contains(Unreadable, ["could not be read", "Template file: layouts/site.mustache",
        "File error: eacces", "views.directory"]),
    Name = zev_errors:format({invalid_template_name, ~"bad name"}),
    assert_contains(Name, ["unsupported name", "Template file: bad name.mustache", "Rename the file"]),
    %% Startup wraps a renderer's failure; a template error is explained as itself.
    lists:foreach(fun({Cause, Message}) ->
        ?assertEqual(Message,
            zev_errors:format({renderer_prepare_failed, mustache, zev_mustache, Cause}))
    end, [{{invalid_template, ~"members/show", {unclosed_section, ~"data.members"}}, Unclosed},
        {{invalid_template, ~"team", {missing_partial, ~"components/card"}}, Partial},
        {{template_file, ~"layouts/site", eacces}, Unreadable},
        {{invalid_template_name, ~"bad name"}, Name}]).

invalid_layout_startup_diagnostic_test() ->
    try zev:config(zev_test_hello_app, #{views => #{layout => "private-layout-name"}}) of
        _ -> ?assert(false)
    catch error:Reason:Stack ->
        ?assertEqual({invalid_option, config, layout, expected_atom_binary_or_false}, Reason),
        Message = zev_errors:format({error, Reason, Stack}),
        assert_contains(Message, ["layout", ~S'a binary template name such as ~"layouts/site"',
            "a module atom", "false"]),
        ?assertEqual(nomatch, binary:match(Message, ~"private-layout-name"))
    end.

generic_and_report_diagnostic_test() ->
    Message = zev_errors:format({error, unexpected_failure, []}),
    assert_contains(Message, ["unexpected exception", "error: unexpected_failure", "stack trace"]),
    {"~ts", [Report]} = zev_errors:format_report(
        #{class => error, reason => {missing_callback, sample, routes, 0}, stacktrace => []}),
    assert_contains(Report, ["sample:routes/0", "Implement and export", "/docs/routing/"]).

generic_stack_diagnostic_test() ->
    try erlang:apply(zev_missing_module, missing, []) of
        _ -> ?assert(false)
    catch Class:Reason:Stack ->
        Message = zev_errors:format({Class, Reason, Stack}),
        assert_contains(Message, ["unexpected exception", "zev_missing_module:missing/0", "in function"])
    end.

manifest_diagnostics_test() ->
    Missing = zev_errors:format({asset_manifest_file, "priv/assets.json", enoent}),
    assert_contains(Missing, ["priv/assets.json", "enoent", "Build the assets first",
        "/docs/asset-manifests/"]),
    lists:foreach(fun(Cause) ->
        Message = zev_errors:format({invalid_asset_manifest, Cause}),
        assert_contains(Message, ["styles/site.css", "Rebuild the manifest", "hashes and byte counts"])
    end, [{hash_mismatch, <<"styles/site.css">>},
        {loaded_file_mismatch, <<"styles/site.css">>}, {invalid_path, <<"styles/site.css">>},
        {unexpected_file, <<"styles/site.css">>}]),
    Entry = zev_errors:format({invalid_asset_manifest, {missing_entry_target, <<"main">>}}),
    assert_contains(Entry, ["entry: main", "missing_entry_target", "Rebuild"]),
    Base = zev_errors:format({invalid_asset_manifest, invalid_base}),
    assert_contains(Base, ["asset_manifest.base", "HTTPS URL", "loopback"]),
    Unknown = zev_errors:format({invalid_asset_manifest, {processor_error, #{secret => <<"password">>}}}),
    ?assertEqual(nomatch, binary:match(Unknown, <<"password">>)),
    ?assertEqual(nomatch, binary:match(Missing, <<"#L">>)).

merged_page_options_diagnostic_test() ->
    try zev_view:page(<<"home">>, #{scripts => [<<"relative.js">>]}) of
        _ -> ?assert(false)
    catch error:Reason:Stack ->
        ?assertEqual({invalid_option, view, scripts, expected_url_list}, Reason),
        assert_contains(zev_errors:format({error, Reason, Stack}),
            ["scripts", "binary absolute paths", "HTTP/HTTPS URLs", "Replace the value"])
    end.

startup_wrapper_diagnostic_test() ->
    Reason = {invalid_option, config, port, {expected_integer_range, 0, 65535}},
    Stack = [{zev_config, resolve, 2, []}],
    Wrapped = {error, {{shutdown, {failed_to_start_child, zev_resources, {Reason, Stack}}},
        #{id => {zev_site, sample}}}},
    assert_contains(zev_errors:format(Wrapped), ["Configuration key port", "0 through 65535"]),
    ChildRecord = {child, undefined, {zev_site, sample}, {zev_site_sup, start_link, []},
        permanent, false, infinity, supervisor, [zev_site_sup]},
    assert_contains(zev_errors:format({error, {{Reason, Stack}, ChildRecord}}),
        ["Configuration key port", "0 through 65535"]),
    %% Generic failures retain their exception identity and useful stack.
    Generic = zev_errors:format({exit, {shutdown,
        {failed_to_start_child, worker, {unexpected_failure, Stack}}}, []}),
    assert_contains(Generic, ["unexpected_failure", "zev_config:resolve/2"]).

assert_contains(Message, Pieces) ->
    [?assertNotEqual(nomatch, binary:match(Message, unicode:characters_to_binary(Piece))) || Piece <- Pieces].

bundle_diagnostics_test() ->
    [assert_contains(zev_errors:format(Reason), ["could not render"]) ||
        Reason <- [{unknown_renderer, other}, {unknown_template, ~"missing"}]],
    ?assertError({invalid_option, views, engines, expected_renderer_registration},
        zev:config(zev_test_hello_app, #{views => #{engines => #{~"private_alias" => bad}}})),
    [?assertEqual(zev_errors:format({missing_dependency, M}),
        zev_errors:format({missing_optional_package, M})) || M <- [zev_html, zev_static]],
    assert_contains(zev_errors:format({invalid_option, static, compress, expected_boolean}),
        ["static.compress", "https://hegyessy.github.io/zev-docs/docs/configuration/"]),
    assert_contains(zev_errors:format({invalid_option, static, include, expected_asset_function_list}),
        ["static.include", "zero-argument"]),
    [begin
        Text = zev_errors:format(Reason),
        assert_contains(Text, [Hint]),
        ?assertEqual(nomatch, binary:match(Text, ~"private_value"))
    end || {Reason, Hint} <- [
        {{export_response, ~"/page", {error, private_value}}, "could not export"},
        {{unsupported_export_configuration, sessions}, "export overrides"},
        {{invalid_content_directory, ~"bad"}, "under priv"},
        {{content_prepare_failed, blog, private_value}, "Collection: blog"},
        {browser_sessions_required, "could not handle the request"},
        {{duplicate_asset_name, ~"a.css"}, "Asset: a.css"}]].
