-module(zev_web).
-moduledoc """
Compile routes/middleware into a socket-free application.

Routes: `{Method, Path, Handler}` or `{Method, Path, Middleware, Handler}`.
Handlers receive `zev_http` contexts with binary parameter keys in `params`.
`compile/2` wraps the router, including missing-route responses, in application
middleware. Run with `handle/2` in tests or `zev_cowboy` over HTTP.
`group/2` shares route middleware by returning the same flat route tuples.

In an Erlang shell with the compiled libraries on the code path:

```erlang
App = zev_web:compile([{get, ~"/hello/:name", fun(Ctx) ->
    zev_http:text(zev_http:param(~"name", Ctx))
end}]),
#{status := 200, body := ~"Ada"} =
    zev_web:handle(App, zev_web:request(get, ~"/hello/Ada")).
```
""".
-compile(warn_missing_doc).
-export([compile/1, compile/2, compile/3, group/2, routes/1, handle/2, request/2, request/3]).
-export_type([app/0, route/0]).

-doc "A compiled HTTP handler. Resource middleware may wrap it before passing it to a listener.".
-type app() :: zev_http:handler().
-doc "Route declaration with optional route middleware.".
-type route() :: {atom() | binary(), binary(), zev_http:handler()} |
    {atom() | binary(), binary(), [zev_http:middleware()], zev_http:handler()}.

-doc """
Compiles routes without application middleware: `compile(Routes, [])`.

Methods: `get`, `head`, `post`, `put`, `patch`, `delete`, `options` or binary.
Paths/duplicate checks follow `zev_router:compile/1`; its errors propagate.
Invalid methods raise `{invalid_method, Method}`. Executes no handlers.
""".
-spec compile([route()]) -> app().
compile(Routes) -> compile(Routes, []).

-doc """
Compiles routes with application middleware in list order, outside matching.

Route middleware runs after matching with populated `params`/`route`.
Returns a handler function; starts no process. Declarations/errors: `compile/1`.
""".
-spec compile([route()], [zev_http:middleware()]) -> app().
compile(Routes, Middleware) ->
    compile(Routes, Middleware, #{}).

-doc """
Compiles routes with optional framework error presentation.

The sole option, `error_handler`, is `false` (default) or an ordinary handler
function. It runs once, after application middleware, for router-generated
400/404/405 responses and recovered exceptions (500). Deliberate responses,
including error statuses and automatic OPTIONS, bypass it. A middleware status
change also bypasses it. No handler or middleware is replayed.

The handler receives fresh empty `params` and `state`, an `error` map containing
`status` and `reason` (`bad_path`, `not_found`, `method_not_allowed`, or
`internal_error`), and `error_id` for exceptions. Its request retains only a
recognized method (otherwise `OTHER`); path is `/`, and headers/body/query are
empty. Original request data, session, route, and application state are absent.

Return `default` to keep the response as it left middleware. For a custom response
return only `status`, `headers`, and `body`, with the original error status.
Cookies, session effects, streams, and other metadata are forbidden. Existing
policy headers and already committed middleware cookies survive; representation
headers are replaced with the new body's headers. Missing content type defaults
to plain text. Exceptions or invalid results log sanitized diagnostics and use
the original generic text response, without invoking the handler again.

The core has no view dependency: compose any renderer in this ordinary handler.
Listener body limits/timeouts and HTTP-parser failures occur before this hook.
Its recovery boundary includes the supplied middleware; wrappers outside the
compiled app retain their own lifecycle. With `error_handler => false`, handler
exceptions propagate as before until the caller's request boundary.
Invalid options raise `{invalid_option, web, Key, Reason}`.
""".
-spec compile([route()], [zev_http:middleware()], map()) -> app().
compile(Routes, Middleware, Options) ->
    zev_options:allowed(Options, [error_handler], web),
    ErrorHandler = maps:get(error_handler, Options, false),
    zev_options:require(ErrorHandler =:= false orelse is_function(ErrorHandler, 1),
        web, error_handler, expected_handler_or_false),
    Router = router(Routes),
    Pipeline = zev_http:pipeline(Middleware, fun(Ctx) -> dispatch(Router, Ctx) end),
    case ErrorHandler of
        false -> fun(Ctx) -> strip_marker(Pipeline(Ctx)) end;
        _ -> fun(#{request := Request} = Ctx) ->
            Response = zev_diagnostics:recover(Request, fun() -> checked(Pipeline(Ctx)) end),
            present_error(ErrorHandler, Request, Response)
        end
    end.

-doc """
Prepends shared middleware to each route's existing middleware, returning flat
route tuples accepted by `compile/1,2`. Executes no handlers or middleware.

For example, `group([RequireLogin], [{get, ~"/members", [AssignStore], Handler}])`
returns `[{get, ~"/members", [RequireLogin, AssignStore], Handler}]`.
`group(Outer, group(Inner, Routes))` runs outer middleware before inner middleware;
any middleware can short-circuit by returning a response without calling `Next`.

Combine the result with other route lists using ordinary list operations. Group
middleware runs only after matching, with populated `route` and `params`; it does
not wrap missing routes or automatic method responses. `compile/1,2` retains all
route, middleware, duplicate, HEAD, and OPTIONS validation and matching rules.
Supply ordinary route and middleware lists; composition does not prevalidate
middleware functions or route fields. No path prefix is inferred.
""".
-spec group([zev_http:middleware()], [route()]) -> [route()].
group(Middleware, Routes) when is_list(Middleware), is_list(Routes) ->
    lists:map(fun
        ({Method, Path, Handler}) -> {Method, Path, Middleware, Handler};
        ({Method, Path, Inner, Handler}) when is_list(Inner) ->
            {Method, Path, Middleware ++ Inner, Handler}
    end, Routes).

%% Inspect declarations without executing handlers or middleware. Use the same
%% compilation checks as dispatch; the compiled app remains an ordinary fun.
-doc """
Returns the router's sorted explicit declarations: atom keys `method`/`path`,
binary values.

Applies compilation validation without executing handlers/middleware. Implicit
HEAD matching and OPTIONS responses add no inventory entries.
""".
-spec routes([route()]) -> [#{method := binary(), path := binary()}].
routes(Routes) ->
    [Route || {_, _, {Route, _}} <- zev_router:routes(router(Routes))].

router(Routes) -> zev_router:compile([route(R) || R <- Routes]).

route({Method, Path, Handler}) -> route({Method, Path, [], Handler});
route({Method, Path, Middleware, Handler}) ->
    Route = #{method => method(Method), path => Path},
    {method(Method), Path, {Route, zev_http:pipeline(Middleware, Handler)}}.

method(get) -> <<"GET">>;
method(head) -> <<"HEAD">>;
method(post) -> <<"POST">>;
method(put) -> <<"PUT">>;
method(patch) -> <<"PATCH">>;
method(delete) -> <<"DELETE">>;
method(options) -> <<"OPTIONS">>;
method(Method) when is_binary(Method) -> Method;
method(Method) -> error({invalid_method, Method}).

%% Also usable in a shell or test, without Cowboy or an open socket.
-doc """
Builds request data from method and binary path: `request(Method, Path, #{})`.
Opens no socket and parses no URL/query.
""".
-spec request(atom() | binary(), binary()) -> zev_http:request().
request(Method, Path) -> request(Method, Path, #{}).
-doc """
Builds request data with `Fields` overriding defaults: `headers => #{}`,
`body => <<>>`, `query_string => <<>>`.

Explicit method/path override corresponding fields; method atoms normalize as
in `compile/1`. Caller owns header normalization, request validation and URL
path/query splitting.
""".
-spec request(atom() | binary(), binary(), map()) -> zev_http:request().
request(Method, Path, Fields) ->
    maps:merge(#{headers => #{}, body => <<>>, query_string => <<>>},
        Fields#{method => method(Method), path => Path}).

-doc """
Runs the app with empty `params`/`state`; dispatch adds parameters/route metadata.
Returns a validated response with `x-content-type-options: nosniff`.

Missing routes return 404, malformed paths 400, unsupported methods on known
paths 405 with `allow`. OPTIONS on known paths returns 204 unless an explicit
OPTIONS route matches, whose handler takes precedence. Unhandled exceptions,
invalid responses and unconsumed session effects log sanitized diagnostics and
return generic 500 with an error ID. In-process HEAD retains its body; Cowboy
suppresses it on the wire.
""".
-spec handle(app(), zev_http:request()) -> zev_http:response().
handle(App, Request) ->
    Ctx = #{request => Request, params => #{}, state => #{}},
    Response = zev_diagnostics:boundary(Request, fun() ->
        checked(App(Ctx))
    end),
    zev_http:header(<<"x-content-type-options">>, <<"nosniff">>, maps:remove('$zev_error', Response)).

checked(Result) ->
    %% An unconsumed effect must not produce a false success at transport.
    case is_map(Result) andalso maps:is_key(zev_session, Result) of
        true -> error(session_middleware_required);
        false -> Result
    end.

present_error(Handler, Request, #{'$zev_error' := {#{status := Status} = Error, Base},
    status := Status} = Response) ->
    #{method := Method} = zev_diagnostics:request_info(#{request => Request}),
    SafeRequest = request(Method, ~"/"),
    Ctx = #{request => SafeRequest, params => #{}, state => #{}, error => Error},
    Rendered = zev_diagnostics:recover(SafeRequest, fun() ->
        zev_diagnostics:stage(error_handler, undefined, fun() ->
            case Handler(Ctx) of
                default -> Response;
                #{status := Status, headers := _, body := _} = Result when map_size(Result) =:= 3 ->
                    zev_http:validate(Result);
                _ -> error(invalid_error_response)
            end
        end)
    end),
    merge_error(Rendered, Response, Base);
present_error(_, _, Response) -> strip_marker(Response).

%% Only the default branch can return the original, marked response.
merge_error(Response, Response, _) -> strip_marker(Response);
merge_error(Rendered, Response, Base) ->
    Presentation = case maps:is_key('$zev_error', Rendered) of
        true -> Base;
        false -> Rendered
    end,
    %% Policy belongs to the original pipeline; representation belongs to the
    %% replacement body. The frozen base keeps Allow and the original error ID.
    Policy = maps:merge(maps:without(representation_headers(), maps:get(headers, Response)),
        maps:without(representation_headers(), maps:get(headers, Base))),
    Headers = maps:merge(#{~"content-type" => ~"text/plain; charset=utf-8"},
        maps:merge(maps:get(headers, Presentation), Policy)),
    maps:merge(Presentation#{headers => Headers}, maps:with([cookies], Response)).

strip_marker(Response) when is_map(Response) -> maps:remove('$zev_error', Response);
strip_marker(Result) -> Result.

representation_headers() ->
    [~"content-type", ~"content-encoding", ~"content-range", ~"etag", ~"last-modified",
        ~"content-language", ~"content-location", ~"content-digest", ~"repr-digest",
        ~"digest", ~"content-md5"].

framework_error(Reason, Response) ->
    Response#{'$zev_error' => {#{status => maps:get(status, Response), reason => Reason}, Response}}.

dispatch(Router, #{request := #{method := Method, path := Path}} = Ctx) ->
    case zev_router:match(Router, Method, Path) of
        {ok, {Route, Handler}, Params} ->
            zev_diagnostics:route(Route, fun() -> Handler(Ctx#{params => Params, route => Route}) end);
        not_found -> framework_error(not_found, zev_http:text(404, <<"Not Found">>));
        {error, bad_path} -> framework_error(bad_path, zev_http:text(400, <<"Bad Request">>));
        {method_not_allowed, Methods} ->
            Allow = iolist_to_binary(lists:join(<<", ">>, lists:usort([<<"OPTIONS">> | Methods]))),
            Response = case Method of
                <<"OPTIONS">> -> zev_http:response(204, #{}, <<>>);
                _ -> zev_http:text(405, <<"Method Not Allowed">>)
            end,
            WithAllow = zev_http:header(<<"allow">>, Allow, Response),
            case Method of
                <<"OPTIONS">> -> WithAllow;
                _ -> framework_error(method_not_allowed, WithAllow)
            end
    end.
