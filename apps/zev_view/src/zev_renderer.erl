-module(zev_renderer).
-moduledoc """
Behaviour for independently usable template adapters.

Register `{Module, PreparedOptions}` under a view engine alias. Only `render/3`
is required by views; content collections also require `prepare/2` and
`templates/1`. The site bundle prepares startup/reload snapshots; independent
consumers prepare before `zev_view:middleware/1`.

Use developer-owned names. Renderers own escaping, source validation, and parser
limits. Loading does not publish routes.
""".
-compile(warn_missing_doc).
%% Options are supplied by the application's renderer registration.
%% Implementations return HTML, escaping all ordinary dynamic text.
-doc """
Renders a loaded name with context/prepared options into HTML byte iodata.
Escape ordinary text; tagged `zev_view` content may bypass escaping in body
positions. Views record the stage and propagate exceptions. Compose through
`zev_view:fragment/2..4` to preserve engine recursion checks.
""".
-callback render(binary(), zev_http:context(), map()) -> iodata().

%% The site bundle calls prepare at startup and on resource reload. Direct
%% zev_view middleware users supply prepared registrations themselves.
-doc """
Builds prepared options from a directory and declared options. Load/validate
resources here to avoid request-time file access; the adapter defines keys/errors.

The site bundle calls this optional callback at startup/reload and installs its
map in request snapshots. Independent consumers call it explicitly.
""".
-callback prepare(file:filename_all(), map()) -> map().
%% Static defaults from a loaded template; explicit page data takes precedence.
-doc """
Returns static defaults for a loaded template from prepared options; `#{}` if none.
Explicit page data overrides metadata in layouts. `scripts`/`styles` supply
asset defaults; the content wrapper reads `slug`/`draft` for publication.
""".
-callback metadata(binary(), map()) -> map().
%% Loaded names for explicit parameter routes and optional content collections.
-doc """
Lists loaded binary names without extensions, in adapter-specific order.
Used by explicit parameter routes/content collections; listing does not register routes.
""".
-callback templates(map()) -> [binary()].
-optional_callbacks([prepare/2, metadata/2, templates/1]).
