%% Internal diagnostics shared by web and view, without a server dependency.
%% Never retain exception payloads, function arguments, or request context.
-module(zev_diagnostics).
-moduledoc false.
-compile(warn_missing_doc).
-export([boundary/2, recover/2, route/2, stage/3, format/1, request_info/1,
    option_guidance/3]).

request_info(#{request := Request} = Ctx) ->
    Route = case tracking() of
        #{route := Path} -> Path;
        _ -> case maps:get(route, Ctx, undefined) of
            #{path := Path} -> route_name(Path);
            _ -> unmatched
        end
    end,
    #{method => method(maps:get(method, Request, undefined)), route => Route}.

boundary(Request, Run) ->
    Previous = logger:get_process_metadata(),
    logger:update_process_metadata(#{zev_diagnostics =>
        #{route => unmatched, stage => middleware, callback => undefined}}),
    try recover(Request, Run)
    after restore_metadata(Previous)
    end.

%% Middleware can decorate failures without resetting the current request's
%% route tracking. Independent/nested requests still enter through boundary/2.
recover(Request, Run) ->
    case tracking() of
        undefined -> boundary(Request, Run);
        _ -> try
            Response = Run(),
            stage(response_validation, undefined, fun() -> zev_http:validate(Response) end)
        catch Class:Reason:Stack -> failure(Request, Class, Reason, Stack)
        end
    end.

route(#{path := Path}, Run) ->
    case tracking() of
        undefined -> Run();
        Tracking ->
            set_tracking(Tracking#{route => route_name(Path)}),
            stage(handler, undefined, Run)
    end.

stage(Stage, Callback, Run) ->
    case tracking() of
        undefined -> Run();
        Previous ->
            SafeCallback = callback(Callback),
            Context = case Stage of
                page -> Previous#{page => SafeCallback};
                render -> Previous#{view => SafeCallback};
                layout -> Previous#{layout => SafeCallback};
                _ -> Previous
            end,
            Active = maps:remove(failure, Context#{stage => Stage, callback => SafeCallback}),
            set_tracking(Active),
            try Run() of
                Result -> set_tracking(Previous), Result
            catch Class:Reason:Stack ->
                %% Keep the deepest stage of this exception, but restore active scope.
                %% A middleware that catches it and later fails has a different stack.
                Frames = frames(Stack),
                Failure = case tracking() of
                    #{failure := #{class := Class, stacktrace := Frames} = Existing} -> Existing;
                    _ -> Active#{class => Class, stacktrace => Frames}
                end,
                set_tracking(Previous#{failure => Failure}),
                erlang:raise(Class, Reason, Stack)
            end
    end.

tracking() ->
    case logger:get_process_metadata() of
        #{zev_diagnostics := Tracking} -> Tracking;
        _ -> undefined
    end.
set_tracking(Tracking) -> logger:update_process_metadata(#{zev_diagnostics => Tracking}).
restore_metadata(undefined) -> logger:unset_process_metadata();
restore_metadata(Metadata) -> logger:set_process_metadata(Metadata).

callback({M, F, A}) when is_atom(M), is_atom(F), is_integer(A), A >= 0, A =< 255 -> {M, F, A};
callback(_) -> undefined.

failure(Request, Class, Reason, Stack) ->
    Id = iolist_to_binary([integer_to_binary(erlang:system_time(microsecond), 36),
        "-", integer_to_binary(erlang:unique_integer([positive, monotonic]), 36)]),
    {Kind, Explanation, Hint} = explain(Class, Reason),
    Frames = frames(Stack),
    Location = case [F || #{file := _} = F <- Frames] of
        [First | _] -> First;
        [] -> case Frames of [First | _] -> First; [] -> undefined end
    end,
    Tracking = case tracking() of
        #{failure := #{class := Class, stacktrace := Frames} = Failed} -> Failed;
        undefined -> #{};
        T -> maps:remove(failure, T)
    end,
    Report = maps:merge(Tracking, #{event => zev_request_failed, error_id => Id,
        method => method(maps:get(method, Request, undefined)), class => Class,
        kind => Kind, explanation => Explanation, hint => Hint,
        location => Location, stacktrace => Frames}),
    %% Do not set a custom domain: OTP's default handler filters unknown domains.
    logger:error(Report, #{zev_component => request, zev_diagnostics => Tracking,
        report_cb => fun ?MODULE:format/1}),
    Response = zev_http:header(<<"x-zev-error-id">>, Id,
        zev_http:text(500, <<"Internal Server Error">>)),
    Response#{'$zev_error' => {#{status => 500, reason => internal_error, error_id => Id}, Response}}.

frames(Stack) ->
    [frame(M, F, Args, Info) || {M, F, Args, Info} <- lists:sublist(Stack, 12),
        is_atom(M), is_atom(F)].

frame(Module, Function, Args, Info) ->
    Arity = case Args of A when is_integer(A) -> A; A when is_list(A) -> length(A); _ -> unknown end,
    Base = #{module => Module, function => Function, arity => Arity},
    %% Ignore error_info and argument values carried by some BIF stack frames.
    case {proplists:get_value(file, Info), proplists:get_value(line, Info)} of
        {File, Line} when is_list(File), is_integer(Line), Line > 0 ->
            Name = filename:basename(File),
            case length(Name) =< 160 andalso
                re:run(Name, ~S"^[a-zA-Z0-9_.-]+$", [{capture, none}]) =:= match of
                true -> Base#{file => list_to_binary(Name), line => Line};
                false -> Base
            end;
        _ -> Base
    end.

method(Method) ->
    case lists:member(Method, [<<"GET">>, <<"HEAD">>, <<"POST">>, <<"PUT">>,
        <<"PATCH">>, <<"DELETE">>, <<"OPTIONS">>, <<"CONNECT">>, <<"TRACE">>]) of
        true -> Method;
        false -> <<"OTHER">>
    end.

route_name(Path) when is_binary(Path), byte_size(Path) =< 512 ->
    case unicode:characters_to_binary(Path) of Path -> Path; _ -> unavailable end;
route_name(_) -> unavailable.

explain(error, {badkey, _}) ->
    {missing_map_key, <<"A required map key is missing.">>,
        <<"Check maps:get/2 and := map patterns. For optional keys, use maps:get/3 with a default.">>};
explain(error, browser_sessions_required) ->
    {browser_sessions_required, <<"Browser routes need session configuration.">>,
        <<"Configure sessions in the app's config/0 before using zev:browser().">>};
explain(error, {badmatch, _}) ->
    {pattern_mismatch, <<"A value did not match the pattern on the left of =.">>,
        <<"Handle the possible return shapes with case, or correct the expected pattern.">>};
explain(error, {case_clause, _}) ->
    {unmatched_case, <<"No case branch matched the value.">>,
        <<"Handle the expected success and error results in the case expression.">>};
explain(error, {unknown_template, _}) ->
    {unknown_template, <<"The selected template was not loaded.">>,
        <<"Check the name in render/1 and the file under priv/views. Omit .mustache from the name, then restart after edits.">>};
explain(error, {unknown_asset, _}) ->
    {unknown_asset, ~"Unknown asset: the requested file is not in the loaded asset snapshot.",
        ~"Check the relative filename under priv/static or its manifest alias. Resolve public names with zev_assets:url/2."};
explain(error, {unknown_renderer, _}) ->
    {unknown_renderer, <<"The selected template engine is not registered.">>,
        <<"Register its alias in views.engines and check the engine option in the page.">>};
explain(error, {missing_callback, _, _, _}) ->
    {missing_callback, <<"A required callback is not exported.">>,
        ~"Check the callback shown here and its -export declaration. Pages need render/1 and the named action or method callback."};
explain(error, {missing_module, _}) ->
    {missing_module, <<"A required module could not be loaded.">>,
        <<"Check the module name, its filename, and whether the application compiled successfully.">>};
%% Scope/key/reason may be supplied by application code. Retain fixed guidance,
%% never arbitrary option names or values in a request diagnostic.
explain(error, {invalid_option, view, layout, _}) ->
    {invalid_option, <<"A layout option is invalid.">>,
        ~"Use a binary template name such as layouts/site, an Erlang module exporting render/1, or false for no layout."};
explain(error, {invalid_option, view, _, _}) ->
    {invalid_option, <<"A view or response option is invalid.">>,
        ~"Render results accept status, headers, response_metadata, scripts, and styles. Template options accept engine, layout, scripts, and styles; state belongs to middleware."};
explain(error, {invalid_option, Scope, Key, Reason}) ->
    configuration_option(Scope, Key, Reason);
explain(error, Reason) -> explain_error(Reason);
explain(throw, _) ->
    {unhandled_throw, <<"A thrown value reached the request boundary.">>,
        <<"Catch it where it can be handled, or return an explicit HTTP response.">>};
explain(exit, _) ->
    {request_exit, <<"Request execution exited.">>,
        <<"Check calls to other processes and their lifecycle. The exit payload is omitted.">>}.

%% Every name and hint below is a literal owned by the framework. Even a known
%% scope can carry an application-supplied key/reason containing credentials.
configuration_option(Scope, Key, Reason) ->
    case option_guidance(Scope, Key, Reason) of
        {Name, Hint} ->
            {invalid_option, <<"Configuration option ", Name/binary, " is invalid.">>, Hint};
        undefined ->
            {invalid_option, ~"An option is missing, unsupported, or invalid.",
                ~"Check the option names, required keys, and expected types in the configuration guide."}
    end.

-doc false.
option_guidance(Scope, options, expected_map) ->
    option_map_guidance(Scope);
option_guidance(Scope, options, unknown_keys) ->
    option_keys_guidance(Scope);
option_guidance(supabase, url, Reason) when Reason =:= required; Reason =:= expected_https_origin ->
    {~"supabase.url", ~"Set url to a binary HTTPS origin without credentials, query, fragment, or a non-root path."};
option_guidance(supabase, key, Reason) when Reason =:= required; Reason =:= expected_supabase_key ->
    {~"supabase.key", ~"Set key to a nonempty sb_publishable_ or sb_secret_ key. Legacy JWT keys are unsupported."};
option_guidance(supabase, timeout, expected_positive_integer) ->
    {~"supabase.timeout", ~"Set timeout to a positive integer number of milliseconds."};
option_guidance(supabase, max_body, expected_positive_integer) ->
    {~"supabase.max_body", ~"Set max_body to a positive integer number of bytes."};
option_guidance(supabase, cacerts, expected_nonempty_binary_list) ->
    {~"supabase.cacerts", ~"Set cacerts to a nonempty list of DER certificate binaries."};
option_guidance(supabase, cacerts, {conflicts_with, cacertfile}) ->
    {~"supabase.cacerts", ~"Configure only one trust source: cacerts or cacertfile."};
option_guidance(supabase, cacertfile, expected_existing_pem_path) ->
    {~"supabase.cacertfile", ~"Set cacertfile to a binary or character-list path to an existing PEM file."};
option_guidance(supabase_sessions, client, required) ->
    {~"supabase_sessions.client", ~"Supply a zev_supabase client as client when constructing the session authority."};
option_guidance(supabase_sessions, name, expected_local_or_via_name) ->
    {~"supabase_sessions.name", ~"Use a local process-name atom or {via, Module, Name}; omit name for an unnamed memory authority."};
option_guidance(supabase_sessions, name, expected_store_table_name) ->
    {~"supabase_sessions.name", ~"For a durable authority, omit name or use the same atom as store.table. With zev_supabase_web, set authority to the store.table atom."};
option_guidance(supabase_sessions, idle_timeout_ms, expected_positive_integer) ->
    {~"supabase_sessions.idle_timeout_ms", ~"Set idle_timeout_ms to a positive integer number of milliseconds."};
option_guidance(supabase_sessions, absolute_timeout_ms, expected_positive_integer) ->
    {~"supabase_sessions.absolute_timeout_ms", ~"Set absolute_timeout_ms to a positive integer number of milliseconds."};
option_guidance(supabase_sessions, max_sessions, expected_positive_integer) ->
    {~"supabase_sessions.max_sessions", ~"Set max_sessions to a positive integer session count."};
option_guidance(supabase_sessions, cleanup_interval_ms, expected_positive_integer) ->
    {~"supabase_sessions.cleanup_interval_ms", ~"Set cleanup_interval_ms to a positive integer number of milliseconds."};
option_guidance(supabase_sessions, store, expected_memory_or_mnesia) ->
    {~"supabase_sessions.store", ~"Use memory or {mnesia, #{table => Table, key => Key}} for store."};
option_guidance(supabase_sessions, store, expected_mnesia_store) ->
    {~"supabase_sessions.store", ~"install/1 requires {mnesia, #{table => Table, key => Key}}; memory storage needs no installation."};
option_guidance(supabase_sessions, {store, options}, expected_map) ->
    {~"supabase_sessions.store", ~"Use {mnesia, #{table => Table, key => Key}} with a map of durable-store options."};
option_guidance(supabase_sessions, {store, options}, unknown_keys) ->
    {~"supabase_sessions.store", ~"The durable-store option map accepts only table and key."};
option_guidance(supabase_sessions, {store, table}, Reason) when Reason =:= required; Reason =:= expected_table_atom ->
    {~"supabase_sessions.store.table", ~"Supply a trusted table-name atom other than undefined or schema."};
option_guidance(supabase_sessions, {store, key}, Reason) when Reason =:= required; Reason =:= expected_32_byte_key ->
    {~"supabase_sessions.store.key", ~"Supply 32 random bytes or a zero-argument function returning those same bytes; preserve the key outside the application."};
option_guidance(supabase_web, client, Reason) when Reason =:= required; Reason =:= expected_client ->
    {~"supabase_web.client", ~"Supply a client created by zev_supabase:new/1."};
option_guidance(supabase_web, client, expected_publishable_client) ->
    {~"supabase_web.client", ~"Use a publishable zev_supabase client for browser authentication."};
option_guidance(supabase_web, client, expected_secret_client) ->
    {~"supabase_web.client", ~"Use a secret zev_supabase client for local verification. Keep the client and its credentials on the server."};
option_guidance(supabase_web, authority, Reason) when Reason =:= required; Reason =:= expected_authority ->
    {~"supabase_web.authority", ~"Supply an authority process-name atom or {via, Module, Name}."};
option_guidance(supabase_web, authority, conflicts_with_verify) ->
    {~"supabase_web.authority", ~"Choose authority for provider-managed accounts or verify for local verification; configure only one."};
option_guidance(supabase_web, verify, {expected_function, 2}) ->
    {~"supabase_web.verify", ~"Set verify to a two-argument function accepting username and password."};
option_guidance(supabase_web, authority_options, expected_map) ->
    {~"supabase_web.authority_options", ~"Set authority_options to a map of zev_supabase_sessions options."};
option_guidance(supabase_web, env, expected_map) ->
    {~"supabase_web.env", ~"Set env to a map of binary environment-variable names and binary fallback values."};
option_guidance(supabase_web, authority_options, reserved_keys) ->
    {~"supabase_web.authority_options", ~"Remove client and name from authority_options; they come from the web client and authority options."};
option_guidance(supabase_web, authority_options, requires_authority) ->
    {~"supabase_web.authority_options", ~"Configure authority before supplying authority_options."};
option_guidance(supabase_web, callback_url, expected_callback_url) ->
    {~"supabase_web.callback_url", ~"Set callback_url to an absolute HTTPS URL with a path and without credentials, query, or fragment; HTTP is permitted only on loopback."};
option_guidance(supabase_web, callback_url, requires_authority) ->
    {~"supabase_web.callback_url", ~"Configure authority before supplying callback_url."};
option_guidance(live, components, unknown_keys) ->
    {~"live.components", ~"Use only module and authorize in a named component's options."};
option_guidance(live, components, Reason)
        when Reason =:= expected_nonempty_map_up_to_64; Reason =:= expected_component ->
    {~"live.components", ~"Pass a module or a map of 1 to 64 binary IDs to component modules or options."};
option_guidance(live, region, invalid_identifier) ->
    {~"live.region", ~"Use 1 to 128 ASCII letters, digits, underscores or hyphens for a component ID."};
option_guidance(live, module, invalid_callbacks) ->
    {~"live.module", ~"Choose a module exporting mount/1 and render/1."};
option_guidance(live, authorize, {expected_function, 1}) ->
    {~"live.authorize", ~"Set authorize to a one-argument function: fun(Ctx) -> Boolean end. Only true allows access."};
option_guidance(Scope, Key, _) when
        (Scope =:= json_body andalso Key =:= max_bytes) orelse
        ((Scope =:= query orelse Scope =:= form) andalso
            (Key =:= max_bytes orelse Key =:= max_fields)) ->
    {option_name(Scope, Key), ~"Set a nonnegative integer limit."};
option_guidance(query, duplicates, _) ->
    {~"query.duplicates", ~"Choose reject or list."};
option_guidance(cookie, Key, _) when Key =:= path; Key =:= secure; Key =:= http_only;
        Key =:= max_age; Key =:= same_site ->
    {option_name(cookie, Key), ~"Check the cookie options in zev_http:cookie/4."};
option_guidance(sse, Key, _) when Key =:= heartbeat_ms; Key =:= max_duration_ms;
        Key =:= max_event_bytes; Key =:= work_timeout_ms; Key =:= authorize; Key =:= unauthorized ->
    {option_name(sse, Key), ~"Check the stream options in zev_sse:response/3."};
option_guidance(_, _, _) -> undefined.

%% Only call with scope and key atoms matched against the allowlist above.
option_name(Scope, Key) -> <<(atom_to_binary(Scope))/binary, ".", (atom_to_binary(Key))/binary>>.

option_map_guidance(supabase) -> {~"supabase.options", ~"Pass a map of url, key, timeout, max_body, cacerts, and cacertfile options to zev_supabase:new/1."};
option_map_guidance(supabase_sessions) -> {~"supabase_sessions.options", ~"Pass a map of client, name, store, lifetime, and capacity options to the session authority constructor."};
option_map_guidance(supabase_web) -> {~"supabase_web.options", ~"Pass a map of client, authority, verify, authority_options, and callback_url options to the web constructor."};
option_map_guidance(_) -> undefined.

option_keys_guidance(Scope) ->
    case option_map_guidance(Scope) of
        {Name, Hint} -> {Name, <<"Remove unsupported option keys. ", Hint/binary>>};
        undefined -> undefined
    end.

explain_error(session_middleware_required) ->
    {session_middleware_required, <<"A session helper has no session middleware to apply its changes.">>,
     <<"Add zev_session:middleware/1 before CSRF and the handler on this route.">>};
explain_error(function_clause) ->
    {function_clause, <<"No function clause matched the arguments.">>, <<"Check the callback's argument patterns and guards against the documented context shape.">>};
explain_error(undef) ->
    {undefined_function, <<"A function is missing or not exported.">>, <<"Check the first stack frame's module, function, and arity; compile the module and export the function.">>};
explain_error(badarg) ->
    {invalid_argument, <<"A function received an argument it cannot accept.">>, <<"Check argument types at the source location; binaries and character lists are different Erlang types.">>};
explain_error(badarith) ->
    {invalid_arithmetic, <<"An arithmetic operation failed.">>, <<"Check numeric types and division by zero.">>};
explain_error(invalid_response) ->
    {invalid_response, <<"The handler did not return a valid HTTP response.">>, <<"Return a zev_http response helper, or a page's {render, Data} result. Responses need status, headers, and body.">>};
explain_error(invalid_response_header) ->
    {invalid_response_header, <<"A response header is invalid or reserved for Cowboy.">>, <<"Use lowercase binary header names and binary values without control characters. Use zev_http:cookie/4 for cookies.">>};
explain_error(body_not_allowed) ->
    {body_not_allowed, <<"This response status does not allow a body.">>, <<"Return an empty body for status 204, 205, or 304.">>};
explain_error(expected_rendered_content) ->
    {untrusted_content, <<"An HTML content slot received an untagged value.">>, <<"Use zev_view:fragment to create rendered content. Escape ordinary dynamic text with zev_view:escape/1.">>};
explain_error({invalid_renderer_metadata, _}) ->
    {invalid_renderer_metadata, ~"The renderer returned invalid metadata.",
        ~"Return a map from metadata/2. Use an empty map when there are no defaults."};
explain_error(nested_layouts_not_supported) ->
    {nested_layout, <<"A layout tried to select another layout.">>, <<"Layouts apply once. Remove the layout override from the layout's own result.">>};
explain_error(invalid_layout) ->
    {invalid_layout, ~"A layout must be a binary template name, module name, or false.",
        ~"Use a binary template name such as layouts/site, an atom naming a module exporting render/1, or false to disable the layout."};
explain_error(_) ->
    {unhandled_error, <<"An unexpected error reached the request boundary.">>, <<"Use the source location and sanitized stack trace to reproduce it in a test. Exception payloads are omitted.">>}.

%% Logger's default formatter uses this; structured handlers retain the report map.
format(#{error_id := Id, method := Method, kind := Kind, explanation := Explanation,
    hint := Hint, location := Location} = Report) ->
    Route = case maps:get(route, Report, unmatched) of
        Path when is_binary(Path) -> Path;
        unmatched -> <<"(no route selected)">>;
        _ -> <<"(route unavailable)">>
    end,
    Callback = case maps:get(callback, Report, undefined) of
        {M, F, A} -> io_lib:format(" (~p:~p/~p)", [M, F, A]);
        _ -> ""
    end,
    At = case Location of
        #{module := M0, function := F0, arity := A0, file := File, line := Line} ->
            io_lib:format("~p:~p/~p at ~ts:~p", [M0, F0, A0, File, Line]);
        #{module := M0, function := F0, arity := A0} -> io_lib:format("~p:~p/~p", [M0, F0, A0]);
        _ -> "source location unavailable"
    end,
    Owner = case maps:get(view, Report, maps:get(page, Report, undefined)) of
        {PM, PF, PA} -> io_lib:format("~n  Page: ~p:~p/~p", [PM, PF, PA]);
        _ -> ""
    end,
    Layout = case maps:get(layout, Report, undefined) of
        {LM, LF, LA} -> io_lib:format("~n  Layout: ~p:~p/~p", [LM, LF, LA]);
        _ -> ""
    end,
    {"Ze'ev request failed [~ts]~n  ~ts ~ts~n  Stage: ~p~ts~ts~ts~n  ~p: ~ts~n  At: ~ts~n  Hint: ~ts",
        [Id, Method, Route, maps:get(stage, Report, middleware), Callback, Owner, Layout, Kind, Explanation, At, Hint]}.
