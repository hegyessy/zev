%% User-facing diagnostics for errors found while assembling an application.
%% The original exception reason remains unchanged for callers and tests.
-module(zev_errors).
-moduledoc """
Diagnostics for site assembly errors. `format/1` returns binary descriptions
with repair hints for known configuration/resource failures. Formatting does not
change, handle, or retry exceptions. Other exports integrate OTP errors/logging.
""".
-compile(warn_missing_doc).
-export([format/1, format_error/2, format_report/1, log_startup/4]).

-define(DOCS_ROOT,
    "https://hegyessy.github.io/zev-docs/docs/").

-doc """
Formats `{Class, Reason, Stacktrace}` (`error`, `exit`, or `throw`) or bare `Reason`
as a binary diagnostic. Unwraps recognized startup failures; unknown failures
retain a general Erlang description. Intended for developers/operators, not HTTP
responses. Does not redact arbitrary secret-bearing error terms.
""".
-spec format(term()) -> binary().
format({Class, Reason, Stack}) when
        (Class =:= error orelse Class =:= exit orelse Class =:= throw), is_list(Stack) ->
    format_exception(Class, Reason, Stack);
format(Reason) -> format_exception(error, Reason, []).

%% erl_error uses this callback for exceptions carrying error_info metadata.
-doc false.
format_error(Reason, Stack) -> #{general => format({error, Reason, Stack})}.

-doc false.
-spec log_startup(module(), error | exit | throw, term(), list()) -> ok.
log_startup(Module, Class, Reason, Stack) ->
    logger:error(#{event => zev_site_start_failed, application => Module,
        class => Class, reason => Reason, stacktrace => Stack},
        #{zev_component => startup, report_cb => fun ?MODULE:format_report/1}).

-doc false.
format_report(#{class := Class, reason := Reason, stacktrace := Stack}) ->
    {"~ts", [format({Class, Reason, Stack})]}.

%% OTP wraps initialization failures while retaining the original exception.
%% Only unwrap startup shapes, never arbitrary user tuples.
format_exception(Class, {error, Reason}, Stack) ->
    format_exception(Class, Reason, Stack);
format_exception(Class, {shutdown, {failed_to_start_child, _Id, Reason}}, Stack) ->
    format_exception(Class, Reason, Stack);
format_exception(Class, {failed_to_start_child, _Id, Reason}, Stack) ->
    format_exception(Class, Reason, Stack);
format_exception(Class, {Reason, Child}, Stack)
        when is_tuple(Child), tuple_size(Child) > 0, element(1, Child) =:= child ->
    format_exception(Class, Reason, Stack);
format_exception(Class, {Reason, #{id := _Id}}, Stack) ->
    format_exception(Class, Reason, Stack);
format_exception(Class, {Reason, [{M, F, A, Info} | _] = OriginalStack}, _Stack)
        when is_atom(M), is_atom(F), (is_integer(A) orelse is_list(A)), is_list(Info) ->
    format_exception(Class, Reason, OriginalStack);
format_exception(_Class, {json_file, App, Name, Cause}, _Stack) when is_atom(Cause) ->
    Fix = case Cause of
        invalid_json -> "Check that the file contains one valid JSON value.";
        bad_name -> "Pass the OTP application name from the .app.src file to zev:json_file/2.";
        unsafe_path -> "Use a relative path that stays inside the application's priv directory.";
        _ -> "Check that the file exists under priv/ and the application can read it."
    end,
    diagnostic("the application could not load a JSON file",
        io_lib:format("  Application: ~p\n  File: priv/~ts\n  Reason: ~p", [App, display(Name), Cause]),
        Fix, "small-sites.md");
format_exception(_Class, {invalid_static_name, Name}, Stack) ->
    Path = static_display_path(static_path(Name, Stack)),
    {Pointer, Why} = invalid_name_pointer(Path, Name),
    diagnostic("a static file has an unsupported name",
        ["  ", display(Path), "\n", Pointer, Why],
        ["Rename the file. Static file names may use letters, digits, \".\", \"_\", ",
            "\"-\", \"@\", and \"/\" between folders."],
        "static-assets.md");
format_exception(_Class, {static_size_limit, Limit}, Stack) ->
    Details = case static_size_context(Stack) of
        undefined -> "  The configured static files exceed the total budget.";
        #{path := Path, size := Size, remaining := Remaining} ->
            io_lib:format("  Static file: ~ts\n  Needed: ~B bytes\n  Remaining: ~B bytes",
                [display(static_display_path(Path)), Size, Remaining]);
        #{path := Path, size := Size} ->
            io_lib:format("  Static file: ~ts\n  Needed: ~B bytes",
                [display(static_display_path(Path)), Size])
    end,
    diagnostic("static files exceed the startup memory limit",
        [Details, io_lib:format("\n  Total static.max_bytes: ~B bytes", [Limit])],
        "Remove or shrink files, or raise static.max_bytes deliberately. Originals must fit even when static.compress is false.",
        "static-assets.md");
format_exception(_Class, {asset_manifest_file, Path, Cause}, _Stack) ->
    diagnostic("the asset manifest could not be read",
        io_lib:format("  Manifest file: ~ts\n  File error: ~tp", [display(Path), Cause]),
        "Build the assets first, check asset_manifest.file, and ensure the file is readable.",
        "asset-manifests.mustache");
format_exception(_Class, {invalid_asset_manifest, Cause}, _Stack) ->
    diagnostic("the asset manifest or its files are invalid",
        manifest_location(Cause),
        ["Rebuild the manifest and its fingerprinted files together. Use a supported manifest format, ",
            "safe relative paths, and matching file hashes and byte counts. If the base is invalid, ",
            "set asset_manifest.base to an absolute path or an HTTPS URL (HTTP is allowed on loopback)."],
        "asset-manifests.mustache");
format_exception(_Class, {invalid_option, Scope, Key, Cause}, _Stack)
        when Scope =:= supabase; Scope =:= supabase_sessions;
             Scope =:= supabase_web; Scope =:= live ->
    %% These configuration groups can contain credentials even in malformed
    %% option names/reasons. Share only literal allowlisted request guidance.
    {Name, Hint} = case zev_diagnostics:option_guidance(Scope, Key, Cause) of
        undefined -> {"Configuration options", "Use documented option names and expected value types."};
        Guidance -> Guidance
    end,
    diagnostic("a configuration value is invalid",
        ["  ", Name, "\n  Expected: ", Hint],
        "Correct the configuration. Supplied values are not printed because configuration may contain secrets.",
        option_docs(Scope));
format_exception(_Class, {invalid_option, Scope, options, {unknown_keys, Keys}}, _Stack) ->
    diagnostic("configuration contains unsupported keys",
        ["  ", scope(Scope), "\n  Unknown: ", join_terms(Keys)],
        "Correct the spelling or remove the keys. Only documented settings are accepted.",
        option_docs(Scope));
format_exception(_Class, {invalid_option, Scope, options, expected_map}, _Stack) ->
    diagnostic("a configuration group has the wrong type",
        ["  ", scope(Scope), " must be an Erlang map (#{...})."],
        "Replace the value with a map of documented settings.", option_docs(Scope));
format_exception(_Class, {invalid_option, Scope, Key, required}, _Stack) ->
    diagnostic("a required configuration key is missing",
        ["  ", option_name(Scope, Key)],
        "Add the key with a documented value.", option_docs(Scope));
format_exception(_Class, {invalid_option, Scope, Key, Cause}, _Stack) ->
    diagnostic("a configuration value is invalid",
        ["  ", option_name(Scope, Key), "\n  Expected: ", expectation(Cause)],
        ["Replace the value with one matching the expected form. Supplied values are not printed ",
            "because configuration may contain secrets."],
        option_docs(Scope));
format_exception(_Class, {missing_page_handler, Module}, _Stack) ->
    diagnostic("a page has no request handler",
        io_lib:format("  Page module: ~p", [Module]),
        "Export at least one method callback such as get/1, post/1, or put/1, as well as render/1.",
        "views.md");
format_exception(_Class, {missing_callback, Module, Function, Arity}, _Stack) ->
    diagnostic("a required callback is missing",
        io_lib:format("  ~p:~p/~B", [Module, Function, Arity]),
        "Implement and export the callback, or correct the configured module.",
        callback_docs(Function));
format_exception(_Class, {missing_module, Module}, _Stack) ->
    diagnostic("a configured module could not be loaded",
        io_lib:format("  Module: ~p", [Module]),
        "Correct the module name and ensure its application is listed as a dependency.",
        "views.md");
format_exception(_Class, {unknown_renderer, Engine}, _Stack) ->
    diagnostic("Ze'ev could not render", "a template engine is not registered",
        io_lib:format("  Renderer alias: ~p", [Engine]),
        "Register the alias under views.engines or select an existing renderer.",
        "markdown.md");
format_exception(_Class, {unknown_template, Name}, _Stack) ->
    diagnostic("Ze'ev could not render", "a template was not loaded",
        ["  Template: ", display(Name)],
        "Create the template in views.directory, correct its name, or add it to the renderer's explicit allowlist.",
        "templates.md");
format_exception(_Class, {invalid_template_name, Name}, _Stack) ->
    diagnostic("a template has an unsupported name",
        ["  Template file: ", template_file(Name)],
        "Rename the file. Use letters, digits, underscores, hyphens, and '/' between folders.",
        "templates.md");
format_exception(_Class, {template_file, Name, Cause}, _Stack) ->
    diagnostic("a template file could not be read",
        io_lib:format("  Template file: ~ts\n  File error: ~tp", [template_file(Name), Cause]),
        "Check that the file exists in views.directory and the application can read it.",
        "templates.md");
format_exception(_Class, {invalid_template, Name, {missing_partial, Partial}}, _Stack) ->
    diagnostic("a template includes another template that was not loaded",
        ["  Template file: ", template_file(Name), "\n  Includes: {{> ", display(Partial), "}}"],
        ["Create ", template_file(Partial), " in views.directory, correct the name in the tag, ",
            "or add it to the renderer's explicit allowlist."],
        "components.md");
format_exception(_Class, {invalid_template, Name, Cause}, _Stack) ->
    diagnostic("a template has a syntax error",
        ["  Template file: ", template_file(Name), "\n  Problem: ", template_problem(Cause)],
        ["Correct the tag in that file. Each {{#name}} or {{^name}} section needs a matching ",
            "{{/name}}, and each tag needs its closing braces."],
        "templates.md");
%% The bundle wraps whatever a renderer raises while it loads. A template
%% error already names its file, so explain that rather than the wrapper.
format_exception(Class, {renderer_prepare_failed, _, _, {invalid_template_name, _} = Cause}, Stack) ->
    format_exception(Class, Cause, Stack);
format_exception(Class, {renderer_prepare_failed, _, _, {template_file, _, _} = Cause}, Stack) ->
    format_exception(Class, Cause, Stack);
format_exception(Class, {renderer_prepare_failed, _, _, {invalid_template, _, _} = Cause}, Stack) ->
    format_exception(Class, Cause, Stack);
format_exception(_Class, {renderer_prepare_failed, Alias, Module, Cause}, _Stack) ->
    diagnostic("a template engine could not load its resources",
        io_lib:format("  Alias: ~p\n  Module: ~p\n  Reason: ~tp", [Alias, Module, Cause]),
        "Fix the named renderer's options or the template/resource error it reports.",
        "templates.md");
format_exception(_Class, {invalid_method, Method}, _Stack) ->
    diagnostic("a route has an invalid HTTP method",
        ["  Method: ", display(Method)],
        "Use a nonempty uppercase binary such as <<\"GET\">> or the supported atom get.",
        "routing.md");
format_exception(_Class, {unsupported_page_method, Method}, _Stack) ->
    diagnostic("a page route uses an unsupported HTTP method",
        ["  Method: ", display(Method)],
        "Use GET, HEAD, POST, PUT, PATCH, DELETE, or OPTIONS for page modules; use an ordinary handler for other methods.",
        "views.md");
format_exception(_Class, {invalid_route_path, Path}, _Stack) ->
    diagnostic("a route path is invalid",
        ["  Path: ", display(Path)],
        "Use an absolute binary path. Keep spaces, ?, # and % out of literal segments.",
        "routing.md");
format_exception(_Class, {invalid_parameter, Name}, _Stack) ->
    diagnostic("a route parameter name is invalid or repeated",
        ["  Parameter: ", display(Name)],
        ["Start parameter names with a letter or underscore, then use only letters, digits, ",
            "and underscores. Name each parameter once per path."],
        "routing.md");
format_exception(_Class, invalid_routes, _Stack) ->
    diagnostic("the route table is invalid", [],
        "Return a proper list of route declarations.", "routing.md");
format_exception(_Class, {duplicate_route, Method}, Stack) ->
    Location = case error_cause(Stack) of
        #{path := Path} when is_binary(Path) -> ["\n  Path: ", display(Path)];
        _ -> []
    end,
    diagnostic("two routes resolve to the same method and path shape",
        ["  Method: ", display(Method), Location],
        ["Remove one route or give it a distinct literal path. Parameter names do not make ",
            "otherwise identical paths distinct."],
        "routing.md");
format_exception(_Class, {invalid_route, Route}, _Stack) ->
    diagnostic("a route declaration has the wrong shape",
        io_lib:format("  Route: ~tp", [Route]),
        "Use {Method, Path, Handler} or the documented middleware form.",
        "routing.md");
format_exception(_Class, {unknown_app_module, Module}, _Stack) ->
    diagnostic("the application module could not be loaded",
        io_lib:format("  Module: ~p", [Module]),
        "Check the name in .zev, compile the app, and ensure the module is included in the application.",
        "configuration.mustache");
format_exception(_Class, {cannot_locate_priv_directory, Module}, _Stack) ->
    diagnostic("the application's priv directory could not be located",
        io_lib:format("  Module: ~p", [Module]),
        "Compile the module as part of an OTP application before starting Ze'ev.",
        "configuration.mustache");
%% Preserve both public exception shapes while sharing the repair hint.
format_exception(Class, {missing_optional_package, Application}, Stack) ->
    format_exception(Class, {missing_dependency, Application}, Stack);
format_exception(_Class, {export_response, Path, _}, _Stack) ->
    diagnostic("Ze'ev could not export", "a page response was unsuitable for static export",
        ["  Page: ", display(Path)], "Return a successful unencoded response without streaming or cookies.",
        "static-export.md");
format_exception(_Class, {unsupported_export_configuration, Key}, _Stack) ->
    diagnostic("Ze'ev could not export", "an enabled option is unsupported for static export",
        io_lib:format("  Option: ~p", [Key]), "Disable the option in export overrides.", "static-export.md");
format_exception(_Class, {invalid_content_directory, Path}, _Stack) ->
    diagnostic("a content directory is invalid", ["  Directory: ", display(Path)],
        "Use a real directory under priv without symbolic links.", "content-collections.md");
format_exception(_Class, {content_prepare_failed, Alias, _}, _Stack) ->
    diagnostic("a content collection could not be loaded", io_lib:format("  Collection: ~p", [Alias]),
        "Check the directory, front matter and renderer settings for this collection.", "content-collections.md");
format_exception(_Class, browser_sessions_required, _Stack) ->
    diagnostic("Ze'ev could not handle the request", "browser middleware needs sessions",
        "  Middleware: zev:browser()", "Configure sessions with an origin for this site.", "sessions.md");
format_exception(_Class, {duplicate_asset_name, Name}, _Stack) ->
    diagnostic("two assets share a name", ["  Asset: ", display(Name)],
        "Rename one file or remove the duplicate from the included assets.", "static-assets.md");
format_exception(_Class, {missing_dependency, Application}, _Stack) ->
    diagnostic("an enabled feature is missing its package",
        io_lib:format("  Missing application: ~p", [Application]),
        "Add the package at the same Ze'ev version to rebar.config and the owning .app.src applications list.",
        "libraries.md");
format_exception(Class, Reason, Stack) ->
    Exception = case Stack of
        [] -> io_lib:format("  ~p: ~tp", [Class, Reason]);
        _ -> erl_error:format_exception(Class, Reason, Stack)
    end,
    diagnostic("application setup raised an unexpected exception",
        Exception,
        ["Use the exception and its stack trace for debugging. If this came from framework ",
            "validation, report the complete diagnostic."],
        false).

diagnostic(Summary, Location, Fix, Docs) ->
    diagnostic("Ze'ev could not start", Summary, Location, Fix, Docs).

diagnostic(Prefix, Summary, Location, Fix, Docs) ->
    Link = case Docs of
        false -> [];
        _ -> ["\n\nDocumentation: ", ?DOCS_ROOT, filename:rootname(Docs), "/"]
    end,
    unicode:characters_to_binary([
        Prefix, ": ", Summary, ".\n\n",
        Location, "\n\n", Fix, Link
    ]).

%% Manifest errors may originate in a third-party processor. Show only known
%% validation labels and file/alias locations, never arbitrary embedded values.
manifest_location({Kind, Path}) when Kind =:= invalid_path; Kind =:= invalid_hash;
        Kind =:= invalid_bytes; Kind =:= size_mismatch; Kind =:= hash_mismatch;
        Kind =:= missing_loaded_file; Kind =:= loaded_file_mismatch;
        Kind =:= unsupported_file; Kind =:= unexpected_file; Kind =:= not_directory;
        Kind =:= invalid_static_directory ->
    io_lib:format("  asset_manifest file: ~ts\n  Validation: ~p", [display(Path), Kind]);
manifest_location({Kind, Alias}) when Kind =:= invalid_alias; Kind =:= missing_entry_target ->
    io_lib:format("  asset_manifest entry: ~ts\n  Validation: ~p", [display(Alias), Kind]);
manifest_location({file_error, Path, Cause}) when is_atom(Cause) ->
    io_lib:format("  asset_manifest file: ~ts\n  File error: ~p", [display(Path), Cause]);
manifest_location(Cause) when is_atom(Cause) ->
    io_lib:format("  asset_manifest configuration\n  Validation: ~p", [Cause]);
manifest_location(_) -> "  asset_manifest configuration failed validation".

scope(config) -> "Application config/0 or startup overrides";
scope(app) -> "Application config/0";
scope(startup) -> "Startup overrides";
scope(views) -> "views configuration";
scope(static) -> "static configuration";
scope(view) -> "Page or view options";
scope(Scope) -> io_lib:format("~p options", [Scope]).

option_name(static, Key) -> io_lib:format("Configuration key static.~p", [Key]);
option_name(config, static_prefix) -> "Configuration key static.prefix";
option_name(config, Key) -> io_lib:format("Configuration key ~p", [Key]);
option_name(Scope, Key) -> io_lib:format("~ts key ~p", [scope(Scope), Key]).

option_docs(asset_manifest) -> "asset-manifests.mustache";
option_docs(supabase) -> "supabase-existing.mustache";
option_docs(supabase_sessions) -> "supabase-existing.mustache";
option_docs(supabase_web) -> "supabase-existing.mustache";
option_docs(live) -> "live-components.md";
option_docs(view) -> "views.md";
option_docs(views) -> "configuration.mustache";
option_docs(static) -> "configuration.mustache";
option_docs(app) -> "configuration.mustache";
option_docs(_) -> "configuration.mustache".

%% Template errors carry the name relative to views.directory, without the
%% extension. Show the file a developer would open.
template_file(Name) -> [display(Name), ".mustache"].

template_problem({unclosed_section, Tag}) ->
    ["the section opened for ", display(Tag), " has no closing {{/", display(Tag), "}}"];
template_problem({unexpected_section_end, Tag}) ->
    ["{{/", display(Tag), "}} does not close the section that is open at that point"];
template_problem(unclosed_tag) -> "a tag is missing its closing braces";
template_problem(invalid_delimiters) -> "a {{=...=}} tag that changes the delimiters is malformed";
template_problem(Cause) -> io_lib:format("~tp", [Cause]).

callback_docs(routes) -> "routing.md";
callback_docs(_) -> "views.md".

expectation(expected_alias_list) -> "a list of collection aliases (atoms)";
expectation(expected_asset_function_list) -> "a list of zero-argument asset functions";
expectation(expected_binary_asset_map) -> "a map of binary file names to binary contents";
expectation(expected_page_module) -> "a page module atom";
expectation(expected_path_list) -> "a list of binary paths";
expectation(expected_relative_priv_directory) -> "a relative directory under priv";
expectation(expected_route) -> "a nonempty binary route path";
expectation(expected_text_or_json) -> "text or json";
expectation(renderer_alias_conflict) -> "a unique alias distinct from the default engine and registered renderers";
expectation(expected_map) -> "an Erlang map (#{...})";
expectation(expected_boolean) -> "true or false";
expectation(expected_integer) -> "an integer";
expectation(required_when_static_disabled) -> "asset_manifest.base when static is false";
expectation(expected_url_list) -> "a list of binary absolute paths or HTTP/HTTPS URLs, without whitespace or backslashes";
expectation(expected_atom) -> "an atom";
expectation(expected_atom_or_false) -> "an atom or false";
expectation(expected_atom_binary_or_false) ->
    ~S'a binary template name such as ~"layouts/site", a module atom, or false';
expectation(expected_map_or_false) -> "a map or false";
expectation(expected_path) -> "a nonempty file path";
expectation(expected_path_or_false) -> "a nonempty file path or false";
expectation(expected_path_prefix) ->
    "a path prefix such as <<\"/static\">>, using letters, digits, underscores, and hyphens";
expectation(expected_ip_tuple) -> "an IPv4 four-number tuple or IPv6 eight-number tuple";
expectation(expected_middleware_list) -> "a list of two-argument middleware functions";
expectation(expected_error_templates) ->
    ~S'a map such as #{404 => ~"404"} with template names for 400, 404, 405 or 500';
expectation(templates_require_views) -> "views enabled when using error templates";
expectation(expected_handler_or_false) -> "a one-argument handler or false";
expectation(expected_boolean_or_map) -> "true, false, or an options map";
expectation(expected_registered_alias) -> "an alias present in views.engines";
expectation(expected_renderer_registration) -> "{Module, OptionsMap}";
expectation(expected_memory_or_adapter) -> "memory or {AdapterModule, Reference}";
expectation(concrete_origin_required) ->
    "an explicit sessions.origin for socket-free compilation; use zev_test:with_app/3 for browser tests "
    "or zev:compile(App, #{port => 0, sessions => false}) for public-route tests";
expectation(development_server_required) ->
    "zev server for a development origin; set APP_ORIGIN to the public HTTPS origin for packaged startup";
expectation(development_requires_loopback_listener) ->
    "a listener bound to 127.0.0.1 or ::1 for a development origin; set an explicit HTTPS origin for other binds";
expectation({expected_integer_range, Min, infinity}) ->
    io_lib:format("an integer greater than or equal to ~B", [Min]);
expectation({expected_integer_range, Min, Max}) ->
    io_lib:format("an integer from ~B through ~B", [Min, Max]);
expectation({unknown_keys, Keys}) -> ["documented keys; unknown: ", join_terms(Keys)];
expectation(Cause) -> io_lib:format("~tp", [Cause]).

join_terms(Terms) ->
    lists:join(", ", [io_lib:format("~p", [Term]) || Term <- Terms]).

static_path(Name, Stack) ->
    case error_cause(Stack) of
        #{path := Path} -> Path;
        Path when is_list(Path); is_binary(Path) -> Path;
        _ -> Name
    end.

%% Rebar exposes priv files through _build. Point people at the app-owned path
%% they should edit; retain an absolute custom directory when it is outside priv.
static_display_path(Path) ->
    Parts = filename:split(characters(Path)),
    case lists:member("priv", Parts) of
        true ->
            After = lists:takewhile(fun(Part) -> Part =/= "priv" end, lists:reverse(Parts)),
            filename:join(["priv" | lists:reverse(After)]);
        false -> Path
    end.

static_size_context(Stack) ->
    case error_cause(Stack) of
        #{path := _, size := _} = Context -> Context;
        _ -> undefined
    end.

error_cause([{_, _, _, Info} | _]) ->
    case proplists:get_value(error_info, Info, #{}) of
        #{cause := Cause} -> Cause;
        _ -> undefined
    end;
error_cause(_) -> undefined.

invalid_name_pointer(Path, Name) ->
    PathChars = characters(Path),
    NameChars = characters(Name),
    case invalid_character(NameChars, 0) of
        {Index, Character} ->
            Offset = max(0, length(PathChars) - length(NameChars) + Index),
            {[$ , $  | lists:duplicate(Offset, $ )] ++ "^ ",
                io_lib:format("\"~tc\" is not allowed", [Character])};
        none -> {"  ", "Remove leading, trailing, or repeated '/' characters so every path segment has a name."}
    end.

invalid_character([], _Index) -> none;
invalid_character([Character | Rest], Index) ->
    case allowed_static_character(Character) of
        true -> invalid_character(Rest, Index + 1);
        false -> {Index, Character}
    end.

allowed_static_character(C) ->
    lists:member(C, "@./_-") orelse
        (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9).

characters(Value) when is_binary(Value) ->
    case unicode:characters_to_list(Value) of List when is_list(List) -> List; _ -> binary_to_list(Value) end;
characters(Value) when is_list(Value) -> Value;
characters(Value) -> lists:flatten(io_lib:format("~tp", [Value])).

display(Value) -> characters(Value).
