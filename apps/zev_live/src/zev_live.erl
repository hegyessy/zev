-module(zev_live).
-moduledoc """
Add server-rendered components to an ordinary HTTP response.

Declare a module on a route with `components/2`. Place `component(Ctx)`
beside a form, in a sidebar, or as the entire body. Declare a map of modules
and use `component(Ctx, Id)` when several parts of the page change independently.
Each connected component has its own process, access check and ordered events.
All components in a document share one stream. To pass a current value between
two of them, expose it with `outputs/1` and connect it in `components/1`.

Implement `mount/1` and `render/1`. Add `handle_event/3` for browser input and
`handle_info/2` for Erlang messages. Mounts are repeatable. Subscribe only
during the connected mount. Use process lifetime to clean up subscriptions.

Keep permanent records in application storage. Reconnection mounts fresh
state. Eligible live form drafts recover and revalidate. A lost response can
leave a save uncertain. Reread stored data before trying again. For ordinary
forms, see `zev_enhance`. A component can sit beside a form without taking
ownership of its inputs or its original revision.

Include `assets/0` in the site's static assets or serve `client/0` directly.
The [live member editor tutorial](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/live-member-editor.md)
covers private components, draft recovery and resource limits.
""".
-compile(warn_missing_doc).
-export([components/1, components/2, component/1, component/2, client/0, assets/0, rows/3]).
-export_type([declarations/0]).

-doc """
Load one component's initial state and return `{ok, State}`.

HTTP rendering sets `Ctx.live.connected = false`. The connected process mounts
again with `true`. `Ctx.live.region` is the binary ID (`~"main"` for a single
module). Subscribe only during connected mount, where `self()` is the
component process. Mount can run again after a disconnect.

`Ctx` includes the route parameters, middleware state and session snapshot.
Both mounts omit the Cookie and Authorization headers, request body and
`state.form`. Use `zev_session:get/3` to read the snapshot. Change the session
in an ordinary HTTP handler. The initial state is discarded after rendering.
Connected state lasts until its process ends.
""".
-callback mount(zev_http:context()) -> {ok, term()}.

-doc """
Handle a browser event for this component and return `{ok, NextState}`.
Omit this callback for a read-only component. Browser events then return 400.

`Name` comes from `data-zev-change`/`data-zev-submit`: a 1–128-byte binary of
ASCII letters, digits, `_`, or `-`. `Fields` maps binary names to UTF-8 binaries
or lists for repeated names. Explicit file submissions provide
`#{filename => Binary, content_type => Binary, data => Bytes}`; repeated fields
may mix text/files. Unchecked checkboxes and disabled controls are omitted.
Files do not participate in change validation or draft recovery.

Match allowed names; validate all field shapes/values. File metadata/bytes are
untrusted; applications choose storage paths. Save handlers must revalidate
values and check record permission atomically with the write, even after draft
validation.

Events run sequentially. Ze'ev calls `render/1` when the state changes.
Represent validation errors in state.

After a successful explicit submission, return `{replace, ~"/books"}` to
load a page and replace the current browser history entry. Choose the
destination in application code. Use a root-relative path starting with
one slash, optionally with a query. Use at most 2048 visible ASCII bytes,
without backslashes or fragments. Percent-encode non-ASCII text.

The destination travels only in the event response. State stays unchanged
and the browser waits for acknowledgement. Changes and automatic draft
revalidation cannot navigate. A lost response never replays the action.
An invalid destination returns 409. Other unexpected results and exceptions
fail this component.
""".
-callback handle_event(binary(), map(), term()) -> {ok, term()} | {replace, binary()}.

-doc """
Optionally handle an ordinary Erlang message and return `{ok, NextState}`.

Only the receiving component handles the message. Ignore irrelevant messages
with `{ok, State}`. Changed state renders again. Keep work bounded.
Exceptions or invalid returns fail the receiving process.
Declared inputs arrive as `{input, Name, Value}`. See `components/1`.
Omit this callback when there are no inputs or messages to handle.
""".
-callback handle_info(term(), term()) -> {ok, term()}.

-doc """
Expose current values to other components in this document.

Return a map with atom keys. Keep this function pure. Ze'ev calls it after
a connected mount and state changes when another placed component uses an
output. Only requested keys leave this process. Values stay on the server.
Use `none` to clear a value. An absent key has the same effect.

For example, a volunteer can expose the publication date being checked
with `outputs(#{checking := Value}) -> #{checking => Value}.`. See `components/1`.
""".
-callback outputs(term()) -> #{atom() => term()}.
-optional_callbacks([handle_event/3, handle_info/2, outputs/1]).

-doc """
Render the component's contents as UTF-8 `iodata()`.

Encode non-ASCII text as UTF-8. Escape untrusted values with a renderer
such as `zev_html`. Ze'ev adds the wrapper. The host page owns the layout.

Runs after mount and state changes. The client updates the DOM using full HTML
or a text patch. Stable, unique form/control IDs preserve compatible controls,
focus, and drafts. Live-update scripts are not automatically executed; initial
HTTP scripts follow browser behavior.

Return valid UTF-8 iodata. `render_bytes` (default 262,144) bounds each
HTTP preview and the combined output of one connected document.
Keep rendering free of business writes.
""".
-callback render(term()) -> iodata().

-doc """
Render ordered {key, input} pairs as trusted UTF-8 HTML inside render/1.
Use one unique scope per list in the component. Include the identity of
the authorized view and change the scope when access changes. Check
permission before building the list. Live retains the most recent inputs
and rendered bytes in this worker. The same renderer and equal inputs
reuse the previous result at a key, even after a move. Keep the renderer
pure, escape user text and include all display dependencies in the input.

Give each item a stable DOM id as well. Insert the result as one
unmodified block, in call order. Live can then send references to parts
of the previous HTML. Clients without this capability use ordinary
updates. Outside a Live render the function simply returns the markup.
For an explicit cache without Live, see zev_live_rows:render/3.

Use at most 2,048 rows per component within `render_bytes`. An empty
list counts as one row. If the cache's external term size exceeds twice
the byte budget, Live discards it and sends ordinary updates.
Duplicate scopes, duplicate keys within a list and nested calls fail the
render. A key can be any Erlang term and uses exact equality.
""".
-spec rows(term(), [{term(), T}], fun((T) -> iodata())) -> binary().
rows(Scope, Items, Draw) -> zev_live_rows:rows(Scope, Items, Draw).

-doc "A single module or named components with optional access checks and inputs.".
-type declarations() :: module() | #{binary() => module() |
    #{module := module(), authorize => fun((zev_http:context()) -> boolean()),
      inputs => #{atom() => {binary(), atom()}}}}.

-doc """
Add components to ordinary routes. Use the same declarations as `components/1`.
Here the site's layout loads `zev-live.js` once.

```erlang
routes() ->
    zev_live:components(date_check, [
        {get, ~"/books/:id/card", [zev:browser()], fun card/1}
    ]).

card(Ctx) ->
    zev_view:response(Ctx, zev_live:component(Ctx)).
```

Supply the GET and any existing POST for each path together. The returned
routes run component middleware after the route's own middleware. A GET
without a matching POST gains a POST for live requests at the same path,
with the same middleware. Other submissions to that POST return 400 after
middleware checks. The GET handler only runs for GET and HEAD. The router
keeps each method’s parameter names. Use matching names when the component
reads parameters on both methods.

Apply session and CSRF protection to both methods, for example by wrapping
these routes in `zev_web:group([zev:browser()], Routes)`.
""".
-spec components(declarations(), [zev_web:route()]) -> [zev_web:route()].
components(Declarations, Routes) ->
    Live = components(Declarations),
    All = zev_web:group([], Routes),
    Posts = [shape(Path) || {Method, Path, _, _} <- All, Method =:= post orelse Method =:= ~"POST"],
    Missing = [{post, Path, Middleware, fun(_) -> invalid() end} ||
        {Method, Path, Middleware, _} <- All, Method =:= get orelse Method =:= ~"GET",
        not lists:member(shape(Path), Posts)],
    [{Method, Path, Middleware ++ [Live], Handler} ||
        {Method, Path, Middleware, Handler} <- All ++ Missing].

%% The router matches whole parameter segments regardless of their names.
shape(Path) ->
    [case Part of <<":", _/binary>> -> param; _ -> Part end ||
        Part <- binary:split(Path, ~"/", [global])].

-doc """
Declare independent live components on ordinary browser routes.

```erlang
Live = zev_live:components(#{~"date" => date_check,
    ~"notes" => #{module => book_notes, authorize => fun can_read_notes/1}}),
zev_web:group([zev:browser(), fun load_book/2, Live],
    [{get, ~"/books/:id", fun edit/1}, {post, ~"/books/:id", fun save/1}]).
```

In the HTML handler, place each wanted `component/2` once. Load the deferred
script from `assets/0` once per document. Start the `zev_live` application.
The browser opens one stream for the rendered components. Only POSTs with
`x-zev-live: components` use the live protocol. Keep both methods at the
same URL, with session, CSRF and shared access checks before this middleware.
Ordinary POSTs continue to the application handler unchanged, even if the
live registry stops. In that case the connection request returns 503 and
the client retries the connection.

Pass one callback module for the default ID `~"main"` or map 1–64 binary IDs
(1–128 ASCII letters, digits, `_` or `-`) to callback modules or maps with
`module` and optional `authorize` and `inputs` entries. A browser
can request any declared ID. Omitting a wrapper does not restrict access.
Check each protected component explicitly. Only a return value of `true` from
`authorize(Ctx)` permits access. The default permits everyone on this route.
Use read-only, repeatable checks of current permissions. The trimmed context
carries the route parameters, middleware state and session snapshot.

Connect an output to an input in the receiving component's declaration.

```erlang
zev_live:components(#{
    ~"date" => date_check,
    ~"copy" => #{module => saved_copy, inputs => #{watch => {~"date", checking}}}
}).
```

When the `checking` value from `date_check:outputs/1` changes, Ze'ev calls
`saved_copy:handle_info({input, watch, Value}, State)`. Inputs start at `none`.
When a source stops, its receivers get `none`. A replacement receiver picks up
current values before its first render. Slow receivers can skip intermediate
values. Keep writes that must run once per event in explicit actions.

Input and output names are atoms. Connections must be acyclic. Each component
can have up to 64 inputs. Requested outputs together must fit in `output_bytes`
(default 65,536 bytes per component) in Erlang's external term format.
Exceeding the limit fails the source. Authorize receivers for everything they
can display. Inputs only connect components selected for the same stream.
HTTP previews never exchange inputs.

Each component mounts in its own process with its own messages, sequence,
drafts and callback budget. A crash remounts just that component. If the
replacement fails to mount or crashes within five seconds of the first
failure, that component stays unavailable until reload. Access loss
clears just that component. Session loss ends the whole connection.
A reconnect, including normal rotation after five minutes, remounts all
active components. Submissions are never replayed.
Before and after callbacks and once a second while idle, the worker checks
the session and current component access. Idle checks do not refresh expiry.
The stream checks the session once a second as well. Each check is one
session-store load, so an idle stream costs one load a second plus one for
each component: about 512 a second at 256 connections with one component each.
Expiry, logout, renewal, a session change or store failure ends the session's
stream. Sent HTML cannot be recalled. An offline client learns of access
loss on reconnect.

Malformed events return 400, oversized input 413 and unsupported event content
types or a missing content type 415. Duplicate JSON keys are malformed.
JSON and multipart both yield a scalar for one field value and a list for
multiple values. Access denial returns 403. A stale instance or sequence returns
409, a lost connection 410, and a connection over the admission limit 429.
Configure `limits` in the `zev_live` application environment before startup.
Invalid limits raise `{invalid_option, live_limits, Key, Reason}`. Attach and
lookup misses query connected nodes with a shared one-second timeout.
Defaults allow
256 connections per node (`max_connections`) and 16 per session per node
(`max_connections_per_session`). At most 224 of the 256 may be anonymous
(`max_anonymous_connections`). Assign a verified nonempty binary or integer
`user_id` in middleware state before Live to use the reserved capacity.
This classification grants no component permissions. The default callback and render budget is
five seconds per component operation.
""".
-spec components(declarations()) -> zev_http:middleware().
components(Module) when is_atom(Module) -> components(#{~"main" => Module});
components(Declarations) ->
    zev_options:require(is_map(Declarations) andalso map_size(Declarations) > 0 andalso
        map_size(Declarations) =< 64, live, components, expected_nonempty_map_up_to_64),
    Specs = maps:map(fun declaration/2, Declarations),
    validate_inputs(Specs),
    %% A renderer sees only trusted, lazy slots. An unused slot never mounts.
    Slots = maps:map(fun(Id, Spec) ->
        fun(Ctx) -> preview(Ctx, Id, Spec) end
    end, Specs),
    fun(#{request := #{method := Method, headers := Headers}} = Ctx, Next) ->
        case {Method, maps:find(~"x-zev-live", Headers)} of
            {~"POST", {ok, ~"components"}} -> component_request(Specs, Ctx, token(Ctx));
            {~"POST", {ok, _}} -> invalid();
            _ -> Next(Ctx#{zev_live => Slots})
        end
    end.

declaration(Id, Module) when is_atom(Module) -> declaration(Id, #{module => Module});
declaration(Id, #{module := Module} = Options) ->
    zev_options:require(map_size(maps:without([module, authorize, inputs], Options)) =:= 0,
        live, components, unknown_keys),
    Authorize = maps:get(authorize, Options, fun public/1),
    zev_options:require(is_function(Authorize, 1), live, authorize, {expected_function, 1}),
    validate_module(Id, Module),
    Inputs = maps:get(inputs, Options, #{}),
    zev_options:require(is_map(Inputs) andalso map_size(Inputs) =< 64, live, inputs, invalid_inputs),
    #{module => Module, authorize => Authorize, inputs => Inputs};
declaration(_, _) -> error({invalid_option, live, components, expected_component}, []).

validate_inputs(Specs) ->
    Edges = [validate_input(Name, Link, Id, Module, Specs) ||
        Id := #{module := Module, inputs := Inputs} <- Specs, Name := Link <- Inputs],
    acyclic(Edges).

validate_input(Name, {Source, Output}, Id, Module, Specs)
        when is_atom(Name), is_binary(Source), is_atom(Output) ->
    zev_options:require(is_map_key(Source, Specs), live, inputs, unknown_source),
    #{module := Producer} = maps:get(Source, Specs),
    zev_options:require(erlang:function_exported(Producer, outputs, 1), live, inputs, missing_outputs),
    zev_options:require(erlang:function_exported(Module, handle_info, 2), live, inputs, missing_handle_info),
    {Source, Id};
validate_input(_, _, _, _, _) -> error({invalid_option, live, inputs, invalid_inputs}, []).

%% Remove the ends of chains until no links remain or a cycle prevents progress.
acyclic([]) -> ok;
acyclic(Edges) ->
    Sources = #{From => true || {From, _} <- Edges},
    Rest = [Edge || {_, To} = Edge <- Edges, is_map_key(To, Sources)],
    zev_options:require(Rest =/= Edges, live, inputs, cycle),
    acyclic(Rest).

public(_) -> true.

-doc """
Render the route's only component. Equivalent to `component(Ctx, Id)`
with the single declared ID. Returns trusted HTML iodata. In a Mustache
template place `{{{live}}}` directly in the body.
""".
-spec component(zev_http:context()) -> iodata().
component(#{zev_live := Slots} = Ctx) when map_size(Slots) =:= 1 ->
    [Render] = maps:values(Slots),
    Render(Ctx);
component(#{zev_live := _}) -> error(live_component_id_required);
component(_) -> error(live_components_middleware_required).

-doc """
Render one named component as trusted HTML iodata in an ordinary response.

For example, place `zev_live:component(Ctx, ~"date")` beside a book form.
In Mustache use `{{{live.date}}}`. Place each ID once. Keep component roots
separate and controls inside their own forms. Load `zev-live.js` once in
the enclosing document.

The isolated HTTP mount sets `Ctx.live.connected` to `false` and discards its
state. A failed preview leaves a slot for the connected mount. Denial returns
empty HTML. Missing route configuration or an undeclared ID raises an error.
Use the same middleware to supply route data on GET and POST.
""".
-spec component(zev_http:context(), binary()) -> iodata().
component(#{zev_live := Slots} = Ctx, Id) ->
    Render = maps:get(Id, Slots),
    Render(Ctx);
component(_, _) -> error(live_components_middleware_required).

preview(Ctx, Id, Spec) ->
    Token = token(Ctx),
    Limits = zev_live_config:limits(),
    case zev_live_worker:preview(Id, Spec, component_context(Ctx), Limits) of
        denied -> [];
        failed -> wrapper(Id, <<>>, Token, Limits);
        {ok, Html} -> wrapper(Id, Html, Token, Limits)
    end.

%% Keep the host form, cookie and authorization headers, and render
%% functions out of component callbacks.
component_context(#{request := Request, state := State, zev_session := Session} = Ctx) ->
    Headers = maps:without([~"cookie", ~"authorization"], maps:get(headers, Request)),
    maps:remove(zev_live, Ctx#{
        request := Request#{headers := Headers, body => <<>>},
        state := maps:remove(form, State),
        zev_session := maps:with([snapshot], Session)
    }).

validate_module(Id, Module) ->
    zev_options:require(identifier(Id, 128), live, region, invalid_identifier),
    zev_options:require(is_atom(Module) andalso code:ensure_loaded(Module) =:= {module, Module}
        andalso lists:all(fun({F, A}) -> erlang:function_exported(Module, F, A) end,
            [{mount, 1}, {render, 1}]), live, module, invalid_callbacks).

token(#{state := State} = Ctx) ->
    Token = zev_session:token(Ctx),
    case maps:get(csrf, State, undefined) of
        Token -> Token;
        _ -> error(csrf_middleware_required)
    end.

-doc """
Create the HTTP handler for the shared live component script.

Register a same-origin GET route, such as `/assets/zev-live.js`, and include
`<script src="/assets/zev-live.js" defer></script>` in the layout. Includes the
DOM updater/event client; needs no JavaScript package/build. Content Security
Policy must allow the script and same-origin connections.

In a `zev` application, use `static => #{include => [fun zev_live:assets/0]}` instead of an
explicit route. This serves the installed script through the prepared asset
pipeline, with URL lookup, conditional requests, and optional compression.

Returns 200, `text/javascript; charset=utf-8`, and `Cache-Control: no-cache`.
Reads assets from `zev_live`'s `priv` at construction; missing files raise then.
The client streams updates over POST and sends separate ordered event POSTs to
the page URL. Reconnect mounts fresh state and never replays saves. Protected
routes require the middleware in `components/1`.

Region roots dispatch non-bubbling `zev:connected`, `zev:updating`, `zev:patched`,
`zev:updated` and `zev:ended` browser events. Listen directly on a root or use a document
capture listener. Details contain `connection`, `epoch` (browser lifetime),
and `region`; patch events also contain `version`. Immediately before DOM
reconciliation, `zev:updating` additionally supplies `fragment`, the detached
DocumentFragment about to be rendered. A synchronous trusted controller may
merge its local geometry/interaction attributes into matching elements there.
Keep server-owned content and removal authoritative; this is not a subtree
ignore contract. Each update parses in a fresh document. Do not reuse
`fragment.ownerDocument` as a cache key across updates, retain the fragment
or modify it asynchronously. `zev:patched` runs immediately after reconciliation, before
draft cleanup and focus/scroll restoration; controllers can restore CSSOM state
and capture on retained nodes there. `zev:updated` follows that restoration.
""".
-spec client() -> zev_http:handler().
client() ->
    Body = client_script(),
    fun(_) -> zev_http:response(200, #{
        ~"content-type" => ~"text/javascript; charset=utf-8",
        ~"cache-control" => ~"no-cache"}, Body) end.

-doc """
Returns the public browser assets as a map of logical names to binary contents.

Configure `static => #{include => [fun zev_live:assets/0]}` in a `zev` application
and load `zev_assets:url(Ctx, ~"zev-live.js")` (or the template asset helper).
The bundle serves the installed script at `<static-prefix>/zev-live.js` without
an explicit route or copied JavaScript. It shares the configured static byte
budget, compression, ETags, and resource reload. Its URL stays local and uses
`Cache-Control: no-cache` even with an application asset manifest.
`static => false` disables all serving.

Reads only the two public JavaScript files from this installed application's
`priv` directory. Other private dependency files are never included.
""".
-spec assets() -> #{binary() => binary()}.
assets() -> #{~"zev-live.js" => client_script()}.

client_script() ->
    Dir = code:priv_dir(zev_live),
    {ok, Morph} = file:read_file(filename:join(Dir, "zev-morph.js")),
    {ok, Client} = file:read_file(filename:join(Dir, "zev-live.js")),
    iolist_to_binary([Morph, ~"\n;\n", Client]).

component_request(Specs, Ctx, Token) ->
    case zev_live_form:decode(Ctx, zev_live_config:limits()) of
        {ok, #{~"op" := ~"connect", ~"document" := Document, ~"regions" := Ids} = Input}
                when map_size(Input) =:= 3, is_list(Ids), Ids =/= [], length(Ids) =< 64 ->
            Selected = maps:with(Ids, Specs),
            case identifier(Document, 64) andalso map_size(Selected) =:= length(Ids) of
                true -> connect(Selected, Document, binding(Specs, Ctx, Token), Ctx, Token);
                false -> invalid()
            end;
        {ok, #{~"op" := ~"event", ~"connection" := Id, ~"region" := Region,
                ~"instance" := Instance, ~"seq" := Seq, ~"event" := Name, ~"fields" := Fields} = Input}
                when map_size(Input) =:= 7 ->
            case counter(Seq) andalso identifier(Name, 128) of
                true -> component_call(Specs, Ctx, Token, Id, Region, Instance, fun(Pid) ->
                    zev_live_document:event(Pid, Region, Instance, Seq, Name, Fields)
                end);
                false -> invalid()
            end;
        {ok, #{~"op" := ~"remount", ~"connection" := Id, ~"region" := Region,
                ~"instance" := Instance} = Input} when map_size(Input) =:= 4 ->
            component_call(Specs, Ctx, Token, Id, Region, Instance, fun(Pid) ->
                zev_live_document:remount(Pid, Region, Instance)
            end);
        {error, Status} -> private(zev_http:text(Status, ~"Invalid live event."));
        _ -> invalid()
    end.

counter(Value) -> is_integer(Value) andalso Value > 0 andalso Value =< 9007199254740991.

component_call(Specs, Ctx, Token, Id, Region, Instance, Call) ->
    case identifier(Id, 64) andalso counter(Instance) andalso maps:is_key(Region, Specs) of
        false -> invalid();
        true ->
            Session = zev_session:guard(Ctx),
            #{authorize := Authorize} = maps:get(Region, Specs),
            Binding = binding(Specs, Ctx, Token),
            try
                case zev_live_registry:lookup(Id, Binding) of
                    {error, _} -> private(zev_http:text(410, ~"Connection ended."));
                    {ok, Pid} ->
                        case Session() andalso permitted(Authorize, component_context(Ctx)) of
                            true -> event_result(Call(Pid));
                            false -> zev_live_document:revoke(Pid, Region, Instance), denied()
                        end
                end
            catch exit:_ -> gone() end
    end.

permitted(Authorize, Ctx) ->
    try Authorize(Ctx) =:= true catch _:_ -> false end.

event_result(ok) -> private(zev_http:response(204, #{}, <<>>));
event_result({replace, Path}) ->
    case destination(Path) of
        true -> private(zev_http:response(204, #{~"x-zev-replace" => Path}, <<>>));
        false -> gone()
    end;
event_result(denied) -> denied();
event_result(invalid_region) -> invalid();
event_result(read_only) -> invalid();
event_result(out_of_order) -> gone().

%% Only a root-relative request target. Browsers can interpret a backslash
%% as a slash and strip control characters before resolving a URL.
destination(<<"//", _/binary>>) -> false;
destination(<<"/", _/binary>> = Path) when byte_size(Path) =< 2048 ->
    re:run(Path, ~B"[^!-~]|[#\\]", [{capture, none}]) =:= nomatch;
destination(_) -> false.

wrapper(Id, Html, Token, Limits) ->
    [~"<div data-zev-live data-zev-region=\"", Id, ~"\" data-zev-csrf=\"", Token,
        ~"\" data-zev-frame-bytes=\"",
        integer_to_binary(maps:get(frame_bytes, Limits)), ~"\" data-zev-timeout-ms=\"",
        integer_to_binary(maps:get(transport_timeout_ms, Limits)),
        ~"\"><div data-zev-content>", Html,
        ~"</div><p data-zev-status role=\"status\" aria-live=\"polite\"></p></div>"].

connect(Selected, Document, Binding, Ctx, Token) ->
    Guard = zev_session:guard(Ctx),
    case Guard() of
        false -> denied();
        true ->
            SessionId = crypto:hash(sha256, Token),
            Context = component_context(Ctx),
            case zev_live_registry:available(Document, Binding, SessionId, Context) of
                {error, {capacity, _}} -> private(zev_http:text(429, ~"Too many live connections."));
                {error, unavailable} -> private(zev_http:text(503, ~"Live updates are temporarily unavailable."));
                ok ->
                    Args = #{components => Selected, context => Context,
                        authorize => Guard, session => SessionId},
                    #{request := #{headers := Headers}} = Ctx,
                    Ranges = maps:get(~"x-zev-rows", Headers, undefined) =:= ~"1",
                    connect_stream(Document, Binding, Args, Ranges)
            end
    end.

connect_stream(Document, Binding, Args, Ranges) ->
    Id = binary:encode_hex(crypto:strong_rand_bytes(32)),
    Topic = {zev_live, Id},
    First = atomics:new(1, []),
    Cache = make_ref(),
    Limits = zev_live_config:limits(),
    Snapshot = fun() ->
        Connection = case atomics:compare_exchange(First, 1, 0, 1) of
            ok -> zev_live_registry:attach(Id, Document, Binding, self(), Args#{topic => Topic});
            _ -> zev_live_registry:lookup(Id, Binding)
        end,
        case Connection of
            {ok, Pid} -> frame(Id, zev_live_document:snapshot(Pid), Limits, Cache, Ranges);
            {error, {capacity, _}} -> {error, capacity};
            {error, _} -> error(live_unavailable, [])
        end
    end,
    %% No `authorize` here. The session middleware this response returns through
    %% binds every stream of an existing session to that session's version, and
    %% connect/5 refuses a session that is not stored yet. Passing the same guard
    %% again would load the session twice for each check of an idle stream.
    zev_sse:response([Topic], Snapshot, #{unauthorized => ended(),
        heartbeat_ms => 1000, work_timeout_ms => maps:get(callback_timeout_ms, Limits) + 1500,
        max_event_bytes => maps:get(frame_bytes, Limits)}).

frame(Id, #{version := Version, regions := Regions} = Current, Limits, Cache, Ranges) ->
    case get(Cache) of
        {Current, Frame} -> Frame;
        Previous ->
            Payload = #{connection => Id, version => Version},
            Data = case Previous of
                undefined ->
                    Client = maps:with([request_bytes, field_bytes, max_fields,
                        upload_bytes, frame_bytes, transport_timeout_ms], Limits),
                    Payload#{regions => zev_live_delta:regions(Regions, #{}, 0), limits => Client};
                {#{regions := Old, version := Base}, _} ->
                    Payload#{regions => zev_live_delta:regions(Regions, Old, Base, Ranges)}
            end,
            Frame = #{id => integer_to_binary(Version), event => ~"zev-render", data => json:encode(Data)},
            put(Cache, {Current, Frame}),
            Frame
    end.

ended() -> #{id => ~"ended", event => ~"zev-ended", data => ~"Access ended. Reload to sign in again."}.

%% Events can arrive on a peer. Bind modules and input declarations, never the
%% environment of an authorization function on a particular node.
binding(Specs, #{request := #{path := Path} = Request}, Token) ->
    Components = maps:map(fun(_, Spec) -> maps:with([module, inputs], Spec) end, Specs),
    crypto:hash(sha256, term_to_binary(
        {Components, Path, maps:get(query_string, Request, <<>>), Token}, [deterministic])).

identifier(Value, Max) -> is_binary(Value) andalso byte_size(Value) > 0 andalso
    byte_size(Value) =< Max andalso
    re:run(Value, ~B/^[A-Za-z0-9_-]+\z/, [{capture, none}]) =:= match.
private(Response) -> zev_http:header(~"cache-control", ~"no-store", Response).
denied() -> private(zev_http:text(403, ~"Access ended. Reload to sign in again.")).
invalid() -> private(zev_http:text(400, ~"Invalid live event.")).
gone() -> private(zev_http:text(409, ~"Connection changed. The event will not be retried.")).
