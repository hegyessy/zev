%% The convenience layer. Lower-level packages do not depend on this module.
-module(zev).
-moduledoc """
Assembles applications implementing `zev_app`.

Use `start/1` interactively, `child_spec/1` in your supervision tree, or
`zev_application` as the OTP application callback. Each site owns workers,
resource snapshot, and listener; only one site per application module may run
in a node.

`compile/1` creates a handler without a listener for `zev_web:handle/2`; `config/1`
resolves settings; `routes/1` lists declarations/discovered static files.
These evaluate application callbacks, which should describe configuration
without starting processes. Smaller `zev_*` libraries remain independently usable.
""".
-compile(warn_missing_doc).
-export([start/1, start/2, stop/1, port/1, child_spec/1, child_spec/2,
         compile/1, compile/2, export/3, routes/1, routes/2, config/1, config/2,
         reload_resources/1, browser/0, browser/1, get/2, get/3, post/2, put/2, patch/2, delete/2, json_file/2,
         render/2, render/3, render/4, html/2, html/3, fragment/1]).

-doc """
Declares a GET route in `routes/0`. A binary names a template without its
extension, as in `zev:get(~"/about", ~"about")`. A one-argument function
receives the request context and returns an HTTP response. For a path like
`~"/hello/:name"`, Mustache can read `{{params.name}}` without a callback.

Each of these declares the same route. Choose one per path.

    zev:get(Path, ~"about")
    zev:get(Path, zev_view:page(~"about"))
    {get, Path, zev_view:page(~"about")}

Mix these forms in a route list or pass the list to
`zev_web:group/2`. Matching, HEAD and OPTIONS follow
`zev_web:compile/1`. See `get/3` for template data.
""".
-spec get(binary(), binary() | zev_http:handler()) -> zev_web:route().
get(Path, Name) when is_binary(Path), is_binary(Name) -> get(Path, zev_view:page(Name));
get(Path, Handler) when is_binary(Path), is_function(Handler, 1) -> {get, Path, Handler}.

-doc """
Declares a GET route that renders a template in the configured layout.
Pass a map for fixed data or a function returning a map for each request.

    zev:get(~"/", ~"home", #{title => ~"Work history"})
    zev:get(~"/teams/:slug", ~"team", fun(Ctx) ->
        #{title => zev_http:param(~"slug", Ctx)}
    end)

Both expose `{{data.title}}` in Mustache. A map expression runs when
`routes/0` runs, including during inspection. The function receives the
full context after middleware. A non-map result is a rendering error.
For other statuses or headers use a response handler with `get/2`.
""".
-spec get(binary(), binary(), map() | fun((zev_http:context()) -> map())) -> zev_web:route().
get(Path, Name, Data) when is_binary(Path), is_binary(Name), is_map(Data) ->
    {get, Path, zev_view:page(Name, #{data => Data})};
get(Path, Name, Load) when is_binary(Path), is_binary(Name), is_function(Load, 1) ->
    get(Path, fun(Ctx) -> render(Ctx, Name, Load(Ctx)) end).

-doc """
Declares a POST handler. `zev:post(~"/signup", fun signup/1)` returns
`{post, ~"/signup", fun signup/1}`. The handler receives the request context
and returns a response, for example a redirect or a form from `render/4`.
For browser forms, group the GET and POST routes with `zev:browser()` to
apply session and CSRF middleware.
""".
-spec post(binary(), zev_http:handler()) -> zev_web:route().
post(Path, Handler) when is_binary(Path), is_function(Handler, 1) -> {post, Path, Handler}.

-doc "Declares a PUT handler with the same contract as `post/2`.".
-spec put(binary(), zev_http:handler()) -> zev_web:route().
put(Path, Handler) when is_binary(Path), is_function(Handler, 1) -> {put, Path, Handler}.

-doc "Declares a PATCH handler with the same contract as `post/2`.".
-spec patch(binary(), zev_http:handler()) -> zev_web:route().
patch(Path, Handler) when is_binary(Path), is_function(Handler, 1) -> {patch, Path, Handler}.

-doc "Declares a DELETE handler with the same contract as `post/2`.".
-spec delete(binary(), zev_http:handler()) -> zev_web:route().
delete(Path, Handler) when is_binary(Path), is_function(Handler, 1) -> {delete, Path, Handler}.

-doc """
Returns a 200 HTML response for a named template in the configured layout.
Uses the data map already in `Ctx`, defaulting to `#{}`. Omit the template
extension, as in `zev:render(Ctx, ~"about")`.
""".
-spec render(zev_http:context(), binary()) -> zev_http:response().
render(Ctx, Name) -> render(Ctx, Name, maps:get(data, Ctx, #{})).

-doc """
Renders a named template and its layout with `Data` as the page data.
Equivalent to `render(Ctx, 200, Name, Data)`. For example,
`zev:render(Ctx, ~"profile", #{name => Name})` supplies `{{data.name}}`.
""".
-spec render(zev_http:context(), binary(), map()) -> zev_http:response().
render(Ctx, Name, Data) -> render(Ctx, 200, Name, Data).

-doc """
Returns an HTML response with an explicit status, for example
`zev:render(Ctx, 422, ~"signup", #{error => ~"Enter a name"})`.
`Data` replaces the page data for this render. Parameters, middleware
state and the configured renderer are preserved. Template and layout errors
propagate as in `zev_view:template/2` and `zev_view:response/3`.
""".
-spec render(zev_http:context(), 200..599, binary(), map()) -> zev_http:response().
render(Ctx, Status, Name, Data) when is_map(Data) ->
    View = Ctx#{data => Data},
    zev_view:response(View, Status, zev_view:template(View, Name)).

-doc """
Returns a 200 response for a Zev HTML tree using the configured layout.
For example, `zev:html(Ctx, zev_html:element(p, Message))`. See `html/3`.
""".
-spec html(zev_http:context(), zev_html:children()) -> zev_http:response().
html(Ctx, Tree) -> html(Ctx, 200, Tree).

-doc """
Renders Zev HTML with an explicit HTTP status and applies the configured
layout once. The layout receives the data already in `Ctx`. Binary children
are escaped text. A complete `zev_html:document/1` requires a layout-free
response. Use `zev_http:html/2` for already rendered HTML bytes.
Requires the optional `zev_html` package. Missing code raises
`{missing_optional_package, zev_html}`. Tree errors follow `zev_html:render/1`.
""".
-spec html(zev_http:context(), 200..599, zev_html:children()) -> zev_http:response().
html(Ctx, Status, Tree) ->
    Content = case maps:get(layout, maps:get(view, Ctx, #{}), false) of
        false -> Tree;
        _ -> [Tree]
    end,
    zev_view:response(Ctx, Status, render_html(Content)).

-doc """
Renders a Zev HTML tree for a template body without a layout or HTTP response.
For example, pass `#{controls => zev:fragment(Controls)}` to `render/3` and
insert `{{data.controls}}` in Mustache. Binary children are escaped text.
The resulting tagged content belongs only in HTML body positions.
Passing a complete document raises a `nested_document` tree error.
Use `zev_view:fragment/2` for a named template. Package and tree errors
follow `html/3`.
""".
-spec fragment(zev_html:children()) -> zev_view:content().
fragment(Tree) -> {zev_html, render_html([Tree])}.

render_html(Tree) ->
    case code:ensure_loaded(zev_html) of
        {module, zev_html} -> zev_html:render(Tree);
        {error, _} -> error({missing_optional_package, zev_html})
    end.

-doc """
Reads a JSON file relative to the named OTP application's `priv/` directory.
For example, `zev:json_file(homepage, ~"work-history.json")` returns an array
as a list of maps with binary keys. Use a trusted relative file name.
The file is read on each call. Call from `routes/0` to share the result.

Raises `{json_file, App, Name, Reason}` for an unknown application, unsafe
path, file error or invalid JSON. File contents are omitted from the error.
""".
-spec json_file(atom(), binary()) -> json:decode_value().
json_file(App, Name) when is_atom(App), is_binary(Name) ->
    case code:priv_dir(App) of
        {error, Reason} -> error({json_file, App, Name, Reason});
        Dir ->
            case filelib:safe_relative_path(Name, Dir) of
                unsafe -> error({json_file, App, Name, unsafe_path});
                Path -> read_json(App, Name, filename:join(Dir, Path))
            end
    end.

read_json(App, Name, Path) ->
    case file:read_file(Path) of
        {ok, Bytes} ->
            try json:decode(Bytes)
            catch error:_ -> error({json_file, App, Name, invalid_json})
            end;
        {error, Reason} -> error({json_file, App, Name, Reason})
    end.

%% Apply to selected browser routes; settings live in config/0 under sessions.
-doc "Returns browser middleware with text error responses; equivalent to `browser(#{})`.".
-spec browser() -> zev_http:middleware().
browser() -> browser(#{}).
-doc """
Returns session/CSRF middleware for a route's middleware list.

Configure `sessions` in application `config/0`: the site owns its default memory
store or uses the supplied store. Sole option: `errors => text | json`, default
`text`, selects session/CSRF failure format. Requires Ze'ev's assembled browser
context; absent session configuration raises `browser_sessions_required`.
Session/CSRF packages are optional dependencies and must be installed for use.
Set `sessions.origin => development` for local `zev server` development; the
origin follows the actual loopback listener. See `config/2` for explicit origins
and packaged startup.
""".
-spec browser(#{errors => text | json}) -> zev_http:middleware().
browser(Options) -> zev_browser:middleware(Options).

-doc "Starts a site with its configured settings; equivalent to `start(Module, #{})`.".
-spec start(module()) -> {ok, pid()} | {error, term()}.
start(Module) -> start(Module, #{}).
-doc """
Starts OTP dependencies, then supervises the site's workers/listener.
`Module` implements `zev_app`; overrides follow `config/2`. Returns the site
supervisor PID or startup error. Reusing a running module creates no second
site. Stop with `stop/1`. Configuration/resource failures can prevent startup;
errors retain the original failure.
""".
-spec start(module(), map()) -> {ok, pid()} | {error, term()}.
start(Module, Overrides) ->
    case application:ensure_all_started(zev) of
        {ok, _} -> supervisor:start_child(zev_sup, child_spec(Module, Overrides));
        {error, _} = Error -> Error
    end.

%% Only stop sites started with zev:start. Embedded sites belong to their
%% caller's supervision tree and stop with that tree/application.
-doc """
Stops/removes a site started through `start/1` or `start/2`.
Returns `ok`, `{error, not_found}`, or a supervisor error. Embedded sites from
`child_spec/1` or `zev_application` must stop through their owning supervisor or
OTP application.
""".
-spec stop(module()) -> ok | {error, term()}.
stop(Module) ->
    case whereis(zev_sup) of
        undefined -> {error, not_found};
        _ ->
            Id = {zev_site, Module},
            case supervisor:terminate_child(zev_sup, Id) of
                ok -> supervisor:delete_child(zev_sup, Id);
                Error -> Error
            end
    end.

-doc """
Returns the running listener's bound TCP port, including an assigned `port => 0`.
A missing listener raises an error.
""".
-spec port(module()) -> inet:port_number().
port(Module) ->
    {_, Port} = zev_cowboy:addr({zev, Module}),
    Port.

-doc "Returns a site supervisor child specification using the application's settings.".
-spec child_spec(module()) -> supervisor:child_spec().
child_spec(Module) -> child_spec(Module, #{}).
-doc """
Returns an embedding supervisor child specification with ID `{zev_site, Module}`;
overrides follow `config/2`. Starts nothing. The owner must start its `zev` OTP
dependency before this child. The owning supervisor controls shutdown;
`stop/1` does not stop embedded sites.
""".
-spec child_spec(module(), map()) -> supervisor:child_spec().
child_spec(Module, Overrides) when is_atom(Module), is_map(Overrides) ->
    #{id => {zev_site, Module}, start => {zev_site_sup, start_link, [Module, Overrides]},
      type => supervisor}.

%% Build a socket-free handler for tests. Start required OTP dependencies
%% normally if the application's own callbacks need them.
-doc "Builds a socket-free handler using the application's settings; see `compile/2`.".
-spec compile(module()) -> zev_web:app().
compile(Module) -> compile(Module, #{}).
-doc """
Builds a handler from routes, middleware, templates, and static files. Call with
`zev_web:handle/2` and a request from `zev_web:request/2`.

Evaluates `config/0`/`routes/0` and captures resources; starts no workers, session
store, or listener. Start dependencies and callback/request stores separately.
Overrides follow `config/2`; invalid settings/resources raise errors. An
unresolved `sessions.origin => development` requires a concrete origin override
here; `zev_test:with_app/3` supplies one for isolated application tests.
Public-route tests may pass `sessions => false`. File edits
require compiling another handler.
""".
-spec compile(module(), map()) -> zev_web:app().
compile(Module, Overrides) ->
    {Config, Browser} = zev_config:prepare(Module, Overrides),
    zev_setup:compile_routes(Module, Module:routes(), Config, Browser).

-doc """
Exports selected public pages and configured assets without starting the site.
Requires the optional `zev_static` package; returns its manifest map.

Options: required `pages` is a list of concrete binary paths (it may be empty);
`collections` defaults to `[]` and selects atom aliases from `config/0`'s
`content` declarations; `prefix` defaults to `<<>>` and sets a hosting prefix
such as `~"/project"`; `overrides` defaults to `#{}` and follows `config/2`.
For example, `zev:export(my_app, "_site", #{pages => [~"/", ~"/about"],
collections => [posts], prefix => ~"/project"})`.

Selected collections contribute their configured index page, published articles,
and adjacent assets. Configured static, root, and included assets are exported
automatically. Exact repeated entries are deduplicated; conflicting destinations
fail. No routes or database records are discovered. Explicit renderer collections
can supply ordinary page paths through `pages`, but cannot be selected by alias.

Configuration and routes callbacks run once. Templates, collection contents and
asset bodies share one immutable preparation, including included asset functions.
Requests are anonymous GETs through the application's ordinary middleware and
routes. Select only public pages: authorization is never bypassed. The export
starts no site, listeners, workers, databases, or session stores; your
own callbacks must also avoid starting services or performing unwanted effects.

Sessions and asset manifests are unsupported and raise
`{unsupported_export_configuration, sessions | asset_manifest}` after normal
configuration validation. A deliberate `overrides => #{sessions => false}` can
select a public subset; browser middleware still requires sessions and fails.
Missing `zev_static` raises `{missing_optional_package, zev_static}`.

Every response must be status 200 with only `status`, `headers`, and `body`.
Cookies, session effects, streams, other response metadata, and nonidentity
content encodings fail with `{export_response, Path, Reason}`. `Reason` includes
`{status, Status}`, `{unsupported_fields, Fields}`, `{content_encoding, Encoding}`,
or a callback/validation `{Class, Reason}`. With an `error_handler` configured,
failures recovered by that handler report `{status, 500}`. Redirects are not followed.

Paths follow `zev_static:export/4`: concrete ASCII paths without parameters or
percent escapes. Collections with percent-encoded URLs (including Unicode slugs)
therefore fail clearly with `{invalid_export_path, Path}`. HTML links are rewritten
for the prefix and must target exported entries; CSS URLs are validated but not
rewritten. The existing exporter owns validation and staged replacement, preserving
previous output on rendering or validation failure. See `zev_static:export/4` for
HTML restrictions, filesystem requirements, and other errors.
""".
-spec export(module(), file:filename_all(), map()) -> map().
export(Module, Directory, Options) -> zev_export:export(Module, Directory, Options).

%% A fresh inventory from the app's declarations and configured static files.
%% Configuration and route callbacks run, but no app workers or listener start.
-doc "Lists routes using the application's settings; equivalent to `routes(Module, #{})`.".
-spec routes(module()) -> [#{method := binary(), path := binary()}].
routes(Module) -> routes(Module, #{}).
-doc """
Returns current route inventory with atom keys `method`/`path` and binary values.

Evaluates configuration/routes, including content collections and static files; starts no workers or
listener and does not inspect a running snapshot. Invalid configuration, paths,
or duplicate routes raise errors. Overrides follow `config/2`.
""".
-spec routes(module(), map()) -> [#{method := binary(), path := binary()}].
routes(Module, Overrides) ->
    Config = config(Module, Overrides),
    zev_setup:routes(Module, Module:routes(), Config).

-doc "Resolves application settings without overrides; equivalent to `config(Module, #{})`.".
-spec config(module()) -> map().
config(Module) -> config(Module, #{}).
-doc """
Resolves/validates settings without starting the site. Requires a loadable module
exporting `routes/0`.

Precedence: defaults, optional `Module:config/0`, `PORT`, `Overrides`. An explicit
`port` override bypasses `PORT`. A `PORT` that is empty or only whitespace
counts as not set, and whitespace around a number is ignored; any other value
that is not an integer raises `{invalid_option, config, 'PORT', expected_integer}`,
even when `config/0` sets a port. `views`/`static` merge with defaults;
`views.engines` replaces registrations by name. Other option maps replace
previous maps. `false` disables supported subsystems.

Defaults: loopback IP, port 8080, request/startup logging, Mustache views in
application `priv/views`, assets in `priv/static` at `/static`, root assets in
`priv/public`. Sessions, CORS, and asset manifests are opt-in. Invalid options
raise structured configuration errors.

`sessions.origin => development` explicitly opts into local listener-derived
origins. Only this declaration reads `APP_ORIGIN`: when set, its exact value is
used instead. An omitted `development_http` defaults to `true` for development
or an HTTP override and `false` for an HTTPS override. An explicitly supplied
`development_http` remains authoritative. Ordinary binary origins retain their
existing defaults and never read `APP_ORIGIN`.

Without `APP_ORIGIN`, `config/2` and `routes/2` validate and retain the development
declaration. Starting it requires `zev server` and a listener bound to
`127.0.0.1` or `::1`. Requests use that listener's actual address, including an
OS-assigned port, and never trust the request Host header. Packaged startup
requires an explicit origin, normally your public HTTPS origin. `compile/2`
requires a concrete origin; use `zev_test:with_app/3` for isolated tests.

`static.include` defaults to `[]`. Each zero-argument function returns a map
of logical binary names to binary public asset bodies; for example,
`[fun zev_live:assets/0]`. Resource preparation calls these functions and serves
their declared files under `static.prefix`, with the ordinary byte budget,
compression and revalidation. `zev_assets:url/2` resolves their names, including
when an asset manifest supplies other aliases. Conflicting names/paths fail
preparation. `static => false` disables included assets too.

`views.layout` defaults to `false`. Set it to a binary template name such as
`~"layouts/site"` to use the configured view engine directly, or to a module
exporting `render/1` for computed presentation. Both receive rendered `content`
and `head` slots; explicit page data overrides renderer metadata. Layouts apply
once. Page presentation can override the layout or disable it with `false`.
See `zev_view:middleware/1` and `zev_view:view/2`.

`content` defaults to `#{}`. Each atom alias declares a Markdown collection:

```erlang
content => #{posts => #{directory => ~"priv/content/posts",
    path => ~"/journal/:entry", index => journal_page,
    layout => ~"layouts/article",
    layouts => #{~"feature" => ~"layouts/feature"}}}
```

Install optional `zev_content`, `zev_markdown` and `zev_frontmatter`.
`directory` is a nonempty application-relative path beneath `priv/`, resolved
from the application's BEAM location at preparation, independent of the working
directory. It stays relative in this returned configuration. Descendant
directory symlinks are rejected. A missing directory is an empty collection.
`path` has one final parameter and preceding decoded literal segments. It owns
canonical article URLs and adjacent asset routes. Optional `index` is a page
module served by `zev_view:page/1` at the preceding path (`/journal` here).
Use `zev_content:list/3` in that page; bound article metadata includes its
canonical `url` and the listing's `index_url`. Changing `path` moves them together.

Collections require enabled views and aliases distinct from the default engine,
`mustache`, and explicit `views.engines`. `layout`, `layouts`, and optional
`max_asset_bytes` follow `zev_content:load/2`. The collection uses Markdown's
default escaped HTML policy and front-matter parsing. Unknown options fail.
The complete `content` map replaces earlier declarations when overridden.
Compile/start/reload prepare one immutable snapshot for routes, rendering,
assets and listings. Development watches these directories; a failed reload
retains the previous snapshot. Configuration inspection does not read content.

Shorthand collection routes are public and use application middleware; they
are not inserted into an existing route group. For protected collections or
another renderer, retain explicit `views.engines` and `zev_content:routes/2`
composition inside application-owned groups instead of this shorthand.

For JSON APIs use `early_errors => json` (408/413) and
`error_handler => fun zev_api:framework_error/1` (routing and exceptions).
`error_handler` defaults to `false`. Set `#{404 => ~"404"}` to render
`priv/views/404.mustache` with the configured layout and HTTP 404.
Map keys may be 400, 404, 405 or 500. Values are binary template names.
The error descriptor below supplies template data. Unlisted errors keep
their normal responses. Template maps require enabled views.

An ordinary one-argument handler can render
framework routing failures (400/404/405) and recovered request exceptions (500).
It receives a fresh context with prepared views/assets and `error` containing
`status`, a fixed `reason`, and optional `error_id`. Request path is `/`,
headers/body/query are empty, and state/params are empty. No failed request,
session, store, or exception payload is forwarded. Return `default` to keep
the response as it left middleware, or an ordinary response
with the original status and no cookies, session effects, or stream. The hook
runs once outside the original middleware; failure keeps the generic text
response. Deliberate handler responses and early transport errors are untouched.
See `zev_web:compile/3` and the Development guide's error-page walkthrough.
""".
-spec config(module(), map()) -> map().
config(Module, Overrides) -> zev_config:resolve(Module, Overrides).

%% Refresh templates/assets using the running site's original routes and config.
%% Failure preserves the complete last working snapshot; workers are untouched.
-doc """
Synchronously refreshes running templates/content/static assets atomically,
using startup configuration/routes without rerunning callbacks or restarting
workers. In-flight requests may finish on old snapshots; rebuild failures retain
the complete working snapshot. Returns `ok`, `{error, not_running}`, or
`{error, {Class, Reason}}` for rebuild failure.
""".
-spec reload_resources(module()) -> ok | {error, term()}.
reload_resources(Module) -> zev_resources:reload(Module).
