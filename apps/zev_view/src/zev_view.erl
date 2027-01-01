-module(zev_view).
-moduledoc """
Page handlers, renderer selection, layouts, and HTML fragments.

Register prepared renderers with `middleware/1`; route page modules or fixed
templates through `page/1` or `page/2`. `page(Module, Action)` names an exported
page action explicitly. Page `render/1` selects presentation with
`template/3` or `view/2`. Page data replaces `Ctx.data`, preserving other context.

At most one layout receives tagged `content`/`head` slots and renderer metadata
overridden by explicit page data. Select a layout module, a binary template name
such as `~"layouts/site"`, or `false`. Template layouts use the configured default
engine, including when the page selects another engine. Fragments apply no layout
and register no assets. Renderers and application HTML functions own escaping.

Closed option maps raise `{invalid_option, view, Key, Reason}` for unknown keys
or invalid values. Renderer failures propagate; `zev_diagnostics` records stages.
Application guides: `docs/site/priv/views/docs/views.md`, `templates.md`, `components.md`
and `layouts.md`.
""".
-compile(warn_missing_doc).
-export([page/1, page/2, renderer/2, middleware/1, template/2, template/3, view/1, view/2,
         fragment/2, fragment/3, fragment/4, content/1, response/2, response/3, escape/1]).
-export_type([result/0, content/0]).

-doc """
Opaque rendered HTML with presentation options, returned by page/layout
`render/1`. Construct with `template/3` or `view/2`.
""".
-opaque result() :: {zev_view, iodata(), map()}.
-doc """
Tagged rendered HTML for body positions. A renderer can recognize the
`{zev_html, Iodata}` tag. Obtain it with `fragment/2..4` and extract byte
iodata with `content/1`. The tag neither sanitizes HTML nor makes it safe
inside attributes, scripts, or CSS.
""".
-type content() :: {zev_html, iodata()}.

-doc """
Creates a page-module handler; binary names delegate to `page(Name, #{})`.

Modules require `render/1` and at least one `zev_page` method callback. The
matched route selects the callback; HEAD falls back to GET when needed.
Exports do not register routes. `{render, Data}` or `{render, Data, Options}`
triggers rendering; direct HTTP responses are validated and bypass views/layouts.

Declaration errors: `{missing_module, Module}`,
`{missing_callback, Module, render, 1}`, `{missing_page_handler, Module}`.
Request errors: `{missing_callback, Module, Method, 1}` for an unavailable method,
`{unsupported_page_method, MethodBinary}` for an unsupported method.
""".
-spec page(module() | binary()) -> zev_http:handler().
page(Name) when is_binary(Name) -> page(Name, #{});
page(Module) when is_atom(Module) ->
    require_callback(Module, render, 1),
    Methods = [get, head, post, put, patch, delete, options],
    case lists:any(fun(M) -> erlang:function_exported(Module, M, 1) end, Methods) of
        true -> ok;
        false -> error({missing_page_handler, Module})
    end,
    fun(Ctx) ->
        #{request := #{method := RequestMethod}} = Ctx,
        %% Preserve the router's HEAD -> GET decision, even if head/1 exists.
        RouteMethod = maps:get(method, maps:get(route, Ctx, #{}), RequestMethod),
        Method0 = callback(RouteMethod),
        Method = case Method0 =:= head andalso not erlang:function_exported(Module, head, 1) of
            true -> get;
            false -> Method0
        end,
        invoke_page(Module, Method, Ctx)
    end.

-doc """
Creates an explicit page-action handler or a fixed-template handler.

`page(Module, Action)` takes two trusted atoms. Both `render/1` and `Action/1`
must be exported; declaration errors are `{missing_module, Module}` or
`{missing_callback, Module, Function, 1}`. Construction executes neither callback.
For example, `{get, ~"/members", zev_view:page(my_members_page, index)}` invokes
`my_members_page:index(Ctx)`. Action results follow `zev_page:result/0`, including
render options, session effects, and direct responses. The router determines
allowed methods and HEAD fallback; the action does not redispatch on HTTP methods.
Select action atoms in trusted route declarations, never from request input.
Ordinary function handlers remain suitable for actions returning only responses.

`page(Name, Options)` takes a binary template name and an options map, returning
status 200 with HTML content type. Use a page module to choose response status or
headers. `Name` omits the extension.

Options: `engine` (registered atom alias), `layout` (module exporting `render/1`,
binary template name, or `false`), `data` (map, default `#{}`), `scripts`/`styles` (URL lists, default
`[]`). Omitted engine/layout use request view configuration. See `template/3`
for rendering and `view/2` for asset URLs.
""".
-spec page(module(), atom()) -> zev_http:handler();
          (binary(), map()) -> zev_http:handler().
page(Module, Action) when is_atom(Module), is_atom(Action) ->
    require_callback(Module, render, 1),
    require_callback(Module, Action, 1),
    fun(Ctx) -> invoke_page(Module, Action, Ctx) end;
page(Name, Options) when is_binary(Name) ->
    only_keys(Options, [engine, layout, data, scripts, styles]),
    validate_assets(Options),
    Data = maps:get(data, Options, #{}),
    require(is_map(Data), data, expected_map),
    ViewOptions = maps:without([data], Options),
    fun(Ctx) ->
        render_result(Ctx, Data, #{}, fun(ViewCtx) -> unpack(template(ViewCtx, Name, ViewOptions)) end)
    end.

%% Returns the renderer and prepared options from this request's snapshot.
-doc """
Returns `{Module, PreparedOptions}` from this request's engine snapshot.
Raises `{unknown_renderer, Engine}` if absent, or
`{invalid_option, view, engine, expected_atom}` for a non-atom alias.
""".
-spec renderer(zev_http:context(), atom()) -> {module(), map()}.
renderer(Ctx, Engine) ->
    require(is_atom(Engine), engine, expected_atom),
    Engines = maps:get(engines, maps:get(view, Ctx, #{}), #{}),
    case maps:find(Engine, Engines) of
        {ok, Entry} -> Entry;
        error -> error({unknown_renderer, Engine})
    end.

%% Framework configuration stays outside application state and is scoped
%% to this app's pipeline, never process-global application environment.
-doc """
Creates middleware installing captured configuration in `Ctx.view`, without
changing application environment or state.

Accepted keys:

- `engines`: atom aliases mapped to `{Module, PreparedOptions}`, default `#{}`.
  Modules must export `render/3`; prepared options must be maps. Prepare
  registrations before constructing middleware; this function does not prepare them.
- `engine`: optional registered default alias.
- `layout`: module exporting `render/1`, binary template name without extension,
  or `false` (default). A template layout uses `engine` from this configuration,
  exactly like a module returning `zev_view:template(Ctx, Name)`.

Missing modules/callbacks raise `{missing_module, Module}` or
`{missing_callback, Module, Function, Arity}`.
""".
-spec middleware(map()) -> zev_http:middleware().
middleware(Config) ->
    only_keys(Config, [engine, engines, layout]),
    Engines = maps:get(engines, Config, #{}),
    require(is_map(Engines), engines, expected_map),
    maps:foreach(fun(Name, Registration) ->
        case Registration of
            {Module, Options} when is_atom(Name), is_atom(Module), is_map(Options) ->
                require_callback(Module, render, 3);
            _ -> error({invalid_option, view, engines, expected_renderer_registration})
        end
    end, Engines),
    case maps:find(engine, Config) of
        {ok, Engine} ->
            require(is_atom(Engine), engine, expected_atom),
            require(maps:is_key(Engine, Engines), engine, expected_registered_alias);
        error -> ok
    end,
    validate_layout(maps:get(layout, Config, false)),
    fun(Ctx, Next) -> Next(Ctx#{view => Config}) end.

-doc """
Equivalent to `template(Ctx, Name, #{})`, using configured engine and layout.
""".
-spec template(zev_http:context(), binary()) -> result().
template(Ctx, Name) -> template(Ctx, Name, #{}).
-doc """
Renders a loaded template into a page presentation without applying its layout.

Options: `engine` (default `Ctx.view.engine`), `layout`, `scripts`, `styles`;
see `view/2` for their presentation semantics. Custom `head` content is accepted
by `view/2` only. The registered renderer receives context
and prepared options. Optional `metadata/2` supplies layout data and asset defaults
as a map. Another return type raises `{invalid_renderer_metadata, Module}`.
Unknown aliases raise `{unknown_renderer, Engine}`; template errors belong to
the renderer.

Nested calls share a stack across engines. Re-entering an active `{Engine, Name}`
raises `{render_cycle, Chain}`; a 33rd active render raises
`{render_depth_exceeded, Chain}`. `Chain` contains engine/name pairs from the
outer render through the attempted call.
""".
-spec template(zev_http:context(), binary(), map()) -> result().
template(Ctx, Name, Options) when is_binary(Name) ->
    only_keys(Options, [engine, layout, scripts, styles]),
    validate_assets(Options),
    Config = maps:get(view, Ctx, #{}),
    Engine = maps:get(engine, Options, maps:get(engine, Config, undefined)),
    {Module, EngineOptions} = renderer(Ctx, Engine),
    Stack = maps:get('$zev_render_stack', Ctx, []),
    Key = {Engine, Name},
    Chain = lists:reverse([Key | Stack]),
    case lists:member(Key, Stack) of
        true -> error({render_cycle, Chain});
        false -> ok
    end,
    case length(Stack) >= 32 of
        true -> error({render_depth_exceeded, Chain});
        false -> ok
    end,
    ChildCtx = Ctx#{'$zev_render_stack' => [Key | Stack]},
    Metadata = case erlang:function_exported(Module, metadata, 2) of
        true -> zev_diagnostics:stage(template, {Module, metadata, 2}, fun() ->
            case Module:metadata(Name, EngineOptions) of
                Defaults when is_map(Defaults) -> Defaults;
                _ -> error({invalid_renderer_metadata, Module})
            end
        end);
        false -> #{}
    end,
    Html = zev_diagnostics:stage(template, {Module, render, 3}, fun() ->
        Module:render(Name, ChildCtx, EngineOptions)
    end),
    {zev_view, Body, Presentation} = view(Html, maps:with([layout, scripts, styles], Options)),
    {zev_view, Body, Presentation#{metadata => Metadata}}.

-doc """
Equivalent to `view(Html, #{})`: wraps rendered byte iodata without escaping
or presentation overrides.
""".
-spec view(iodata()) -> result().
view(Html) -> view(Html, #{}).
-doc """
Wraps rendered byte iodata with presentation options; performs no escaping or
URL resolution. Invalid iodata raises `badarg` immediately.

Options:

- `layout`: module exporting `render/1`, binary template name without extension,
  or `false` (disables layout); omission inherits the pipeline default. Binary
  layouts render through the configured default engine, independent of a page's
  `engine` override. They receive the same tagged `content`/`head` slots and
  page metadata overridden by explicit page data as module layouts. A layout
  returning a non-false layout option raises `nested_layouts_not_supported`
  during page rendering.
- `scripts`/`styles`: binary URL lists. Presentation lists override method-result
  lists, which override renderer metadata; `[]` clears defaults. Stylesheet links
  and module-script tags appear only through the layout's `head` slot.
- `head`: trusted rendered HTML tagged `{zev_html, Iodata}`, for example a
  `fragment/2` result. Appended after stylesheet links and module scripts in the
  layout's `head` slot. This content is not escaped or sanitized. The layout
  must include its `head` slot once. With `layout => false`, no head is emitted.

URLs must be rooted paths other than `/`, or `http://`/`https://` with a nonempty
remainder. Protocol-relative paths, backslashes, ASCII whitespace/controls, and
DEL are rejected. Invalid lists raise
`{invalid_option, view, scripts | styles, expected_url_list}`.
""".
-spec view(iodata(), map()) -> result().
view(Html, Options) ->
    only_keys(Options, [layout, scripts, styles, head]),
    validate_assets(Options),
    case maps:find(head, Options) of
        error -> ok;
        {ok, Head} -> _ = iolist_size(content(Head))
    end,
    _ = iolist_size(Html),
    {zev_view, Html, Options}.

%% A partial is rendered content, never a new page/layout boundary.
-doc """
Equivalent to `fragment(Ctx, Name, #{})`, using current context and configured engine.
""".
-spec fragment(zev_http:context(), binary()) -> content().
fragment(Ctx, Name) -> fragment(Ctx, Name, #{}).
-doc """
Renders tagged HTML with inherited page data and slots, no layout or asset
contributions. The sole option, `engine`, overrides the configured alias.
See `template/3` for rendering errors/recursion limits and `fragment/4` for
explicit inputs without inherited slots.
""".
-spec fragment(zev_http:context(), binary(), map()) -> content().
fragment(Ctx, Name, Options) ->
    only_keys(Options, [engine]),
    {zev_view, Html, _} = template(Ctx, Name, Options),
    {zev_html, Html}.

%% Explicit inputs replace page data and do not inherit the layout's content
%% slot. All other context, including the render stack, remains shared.
%% This scopes template inputs; it is not a security sandbox.
-doc """
Renders a fragment with `Inputs` replacing all of `Ctx.data` and inherited
`content`/`head` slots removed. Preserves state, request, parameters, view
configuration, and render stack. The sole option is `engine`; see `fragment/3`.
Input scoping does not restrict renderer access to shared context.
""".
-spec fragment(zev_http:context(), binary(), map(), map()) -> content().
fragment(Ctx, Name, Inputs, Options) when is_map(Inputs) ->
    ChildCtx = maps:without([content, head], Ctx),
    fragment(ChildCtx#{data => Inputs}, Name, Options).

-doc """
Extracts byte iodata without escaping. Non-tagged values raise
`expected_rendered_content`.
""".
-spec content(content()) -> iodata().
content({zev_html, Html}) -> Html;
content(_) -> error(expected_rendered_content).

-doc """
Turns rendered HTML or a `view/2`/`template/3` result into a status-200 HTML
response, applying the configured layout once.

Use from ordinary HTTP handlers or adapters that already have rendered page
content. `Ctx.data` supplies explicit page data (default `#{}`), overriding
renderer metadata in the layout. Other context is preserved. Presentation
options follow `view/2`, including `layout => false` and trusted tagged `head`
content. Layout, renderer, and invalid-content errors propagate as for `page/1`.
Use `response/3` for a different status and `zev_http:header/3` for extra headers.
""".
-spec response(zev_http:context(), result() | iodata()) -> zev_http:response().
response(Ctx, Presentation) -> response(Ctx, 200, Presentation).

-doc """
Like `response/2` with an explicit HTTP status, for example
`response(Ctx, 422, template(Ctx, ~"form"))`. The status follows the same
200 through 599 validation as a page module's render options.
""".
-spec response(zev_http:context(), 200..599, result() | iodata()) -> zev_http:response().
response(Ctx, Status, Presentation) ->
    Data = maps:get(data, Ctx, #{}),
    require(is_map(Data), data, expected_map),
    render_result(Ctx, Data, #{status => Status}, fun(_) -> unpack(Presentation) end).

invoke_page(Module, Action, Ctx) ->
    zev_diagnostics:stage(page, {Module, Action, 1}, fun() ->
        require_callback(Module, Action, 1),
        case Module:Action(Ctx) of
            {render, Data} when is_map(Data) -> render_page(Module, Ctx, Data, #{});
            {render, Data, Options} when is_map(Data) -> render_page(Module, Ctx, Data, Options);
            Response -> zev_http:validate(Response)
        end
    end).

render_page(Module, Ctx, Data, Options) ->
    render_result(Ctx, Data, Options, fun(ViewCtx) ->
        zev_diagnostics:stage(render, {Module, render, 1}, fun() -> unpack(Module:render(ViewCtx)) end)
    end).

render_result(Ctx, Data, Options, Render) ->
    only_keys(Options, [status, headers, response_metadata, scripts, styles]),
    validate_assets(Options),
    Status = maps:get(status, Options, 200),
    require(is_integer(Status) andalso Status >= 200 andalso Status =< 599,
        status, {expected_integer_range, 200, 599}),
    Headers0 = maps:get(headers, Options, #{}),
    require(is_map(Headers0), headers, expected_map),
    Metadata = maps:get(response_metadata, Options, #{}),
    zev_options:allowed(Metadata, [zev_session], response_metadata),
    ViewCtx = Ctx#{data => Data},
    {Html, Presentation} = Render(ViewCtx),
    Assets = maps:merge(maps:with([scripts, styles], maps:get(metadata, Presentation, #{})),
        maps:merge(maps:with([scripts, styles], Options), maps:with([scripts, styles], Presentation))),
    validate_assets(Assets),
    Config = maps:get(view, Ctx, #{}),
    Layout = maps:get(layout, Presentation, maps:get(layout, Config, false)),
    Body = case Layout of
        false -> Html;
        _ ->
            zev_diagnostics:stage(layout, layout_callback(Layout), fun() ->
                validate_layout(Layout),
                LayoutData = maps:merge(maps:get(metadata, Presentation, #{}), Data),
                LayoutCtx = ViewCtx#{data => LayoutData,
                    content => {zev_html, Html}, head => {zev_html,
                        [content(asset_head(Assets)),
                         content(maps:get(head, Presentation, {zev_html, []}))]}},
                {LayoutHtml, LayoutOptions} = unpack(render_layout(Layout, LayoutCtx)),
                %% Layouts do not recursively inherit the default layout.
                case maps:find(layout, LayoutOptions) of
                    error -> ok;
                    {ok, false} -> ok;
                    {ok, _} -> error(nested_layouts_not_supported)
                end,
                LayoutHtml
            end)
    end,
    Headers = maps:merge(#{<<"content-type">> => <<"text/html; charset=utf-8">>}, Headers0),
    Response = zev_http:response(Status, Headers, Body),
    %% Opaque middleware effects are forwarded only after successful rendering.
    %% They cannot replace status, body, headers, or cookies.
    maps:merge(Response, Metadata).

unpack({zev_view, Html, Options}) -> {Html, Options};
unpack(Html) -> _ = iolist_size(Html), {Html, #{}}.

%% URLs are resolved by the application, keeping standalone views independent
%% of any asset-serving library. Only page declarations enter the layout head;
%% rendering a fragment does not register scripts or styles as a side effect.
validate_assets(Options) ->
    lists:foreach(fun(Key) ->
        Values = maps:get(Key, Options, []),
        require(is_list(Values), Key, expected_url_list),
        require(lists:all(fun asset_url/1, Values), Key, expected_url_list)
    end, [styles, scripts]).

asset_url(Url) when is_binary(Url) ->
    Rooted = case Url of <<"/", Rest/binary>> -> not (Rest =:= <<>> orelse
        binary:at(Rest, 0) =:= $/ orelse binary:at(Rest, 0) =:= $\\); _ -> false end,
    Http = case Url of <<"https://", Host/binary>> -> Host =/= <<>>;
        <<"http://", Host/binary>> -> Host =/= <<>>; _ -> false end,
    (Rooted orelse Http) andalso
        lists:all(fun(Byte) -> Byte > 32 andalso Byte =/= 127 andalso Byte =/= $\\ end,
            binary_to_list(Url));
asset_url(_) -> false.

asset_head(Assets) ->
    {zev_html, [[~"<link rel=\"stylesheet\" href=\"", escape(Url), ~"\">\n"] ||
        Url <- maps:get(styles, Assets, [])] ++
        [[~"<script type=\"module\" src=\"", escape(Url), ~"\"></script>\n"] ||
            Url <- maps:get(scripts, Assets, [])]}.

validate_layout(false) -> ok;
validate_layout(Name) when is_binary(Name) -> ok;
validate_layout(Module) when is_atom(Module) -> require_callback(Module, render, 1);
validate_layout(_) -> error({invalid_option, view, layout, expected_atom_binary_or_false}).

layout_callback(Name) when is_binary(Name) -> {?MODULE, template, 2};
layout_callback(Module) -> {Module, render, 1}.

render_layout(Name, Ctx) when is_binary(Name) -> template(Ctx, Name);
render_layout(Module, Ctx) -> Module:render(Ctx).

require_callback(Module, Function, Arity) ->
    case code:ensure_loaded(Module) of
        {module, Module} -> ok;
        _ -> error({missing_module, Module})
    end,
    case erlang:function_exported(Module, Function, Arity) of
        true -> ok;
        false -> error({missing_callback, Module, Function, Arity})
    end.

callback(<<"GET">>) -> get;
callback(<<"HEAD">>) -> head;
callback(<<"POST">>) -> post;
callback(<<"PUT">>) -> put;
callback(<<"PATCH">>) -> patch;
callback(<<"DELETE">>) -> delete;
callback(<<"OPTIONS">>) -> options;
callback(Method) -> error({unsupported_page_method, Method}).

only_keys(Map, Keys) -> zev_options:allowed(Map, Keys, view).
require(Test, Key, Reason) -> zev_options:require(Test, view, Key, Reason).

%% HTML text and quoted attributes only; not a JavaScript/CSS/URL sanitizer.
-doc """
Escapes byte iodata for HTML text/quoted attributes into a binary.

Replaces ampersand, angle brackets, double quotes, and apostrophes with entities.
Unicode input must already be UTF-8 bytes; escaped input is escaped again.
Does not sanitize URLs, JavaScript, or CSS. Invalid iodata raises `badarg`.
""".
-spec escape(iodata()) -> binary().
escape(Text) ->
    Bin = iolist_to_binary(Text),
    case byte_size(Bin) =< 224 of
        true -> iolist_to_binary(escape_short(Bin, Bin));
        false ->
            %% Native searches are faster for long, mostly clean text.
            lists:foldl(fun(C, Acc) -> binary:replace(Acc, <<C>>, entity(C), [global]) end,
                Bin, [$&, $<, $>, $", $'])
    end.

%% Keep each unchanged run intact, including the whole value if clean.
%% The final binary tail is valid iodata consumed by iolist_to_binary/1.
-dialyzer({no_improper_lists, escape_short/2}).
escape_short(<<C, Rest/binary>>, Run) when C =:= $&; C =:= $<; C =:= $>; C =:= $"; C =:= $' ->
    Prefix = binary:part(Run, 0, byte_size(Run) - byte_size(Rest) - 1),
    [Prefix, entity(C) | escape_short(Rest, Rest)];
escape_short(<<_, Rest/binary>>, Run) ->
    escape_short(Rest, Run);
escape_short(<<>>, Run) -> Run.

entity($&) -> ~"&amp;";
entity($<) -> ~"&lt;";
entity($>) -> ~"&gt;";
entity($") -> ~"&quot;";
entity($') -> ~"&#39;".
