-module(zev_page).
-moduledoc """
Behaviour for page rendering with explicit actions or HTTP method handlers.

Export `render/1`, then choose either registration style:

- `zev_view:page(Module, Action)` invokes the exported `Action/1` named in the
  route, for example `index/1` or `create/1`. Action names are trusted atoms from
  application code; no HTTP method callbacks are required.
- `zev_view:page(Module)` selects an optional method callback such as `get/1`.
  Export at least one method callback for this style.

Both styles receive request context and return `result/0`: a render result or a
direct HTTP response bypassing rendering. Exports do not expose routes. Ordinary
function handlers work directly for response-only actions, without this behaviour.

The router selects the route and permitted HTTP methods. For method-based pages,
HEAD falls back to GET without `head/1`; a router's HEAD-to-GET match still calls
`get/1`. An explicit action runs unchanged for that fallback. The transport
suppresses HEAD response bodies.
""".
-compile(warn_missing_doc).
-export_type([result/0, options/0]).
-doc """
Options in an action or method callback's `{render, Data, Options}`:

- `status`: 200..599, default 200.
- `headers`: lowercase binary names and binary values, default `#{}`; may override HTML
  content type.
- `response_metadata`: only `zev_session` operations, default `#{}`. Construct
  with session helpers; effects forward only after successful rendering.
- `scripts`/`styles`: URL lists, default empty unless supplied by renderer
  metadata; presentation options from `render/1` override them. Accepted URLs:
  `zev_view:view/2`.

Unknown keys/invalid values raise `{invalid_option, view, Key, Reason}`;
metadata validation uses scope `response_metadata`.
""".
-type options() :: #{status => 200..599, headers => #{binary() => binary()},
    response_metadata => zev_http:response_metadata(), scripts => [binary()], styles => [binary()]}.
-doc """
Action or method result: render a data map with optional response options, or
return a validated HTTP response directly. Render data becomes `Ctx.data` for `render/1`.
""".
-type result() :: {render, map()} | {render, map(), options()} | zev_http:response().
-doc """
Handles a declared GET route; see `result/0` for render/direct-response results.
""".
-callback get(zev_http:context()) -> result().
-doc """
Handles a declared HEAD route; see `result/0` for results. Without this callback,
`zev_view:page/1` falls back to `get/1`.
""".
-callback head(zev_http:context()) -> result().
-doc """
Handles a declared POST route; see `result/0` for render/direct-response results.
""".
-callback post(zev_http:context()) -> result().
-doc """
Handles a declared PUT route; see `result/0` for render/direct-response results.
""".
-callback put(zev_http:context()) -> result().
-doc """
Handles a declared PATCH route; see `result/0` for render/direct-response results.
""".
-callback patch(zev_http:context()) -> result().
-doc """
Handles a declared DELETE route; see `result/0` for render/direct-response results.
""".
-callback delete(zev_http:context()) -> result().
-doc """
Handles a declared OPTIONS route; see `result/0` for render/direct-response results.
""".
-callback options(zev_http:context()) -> result().
-doc """
Chooses HTML after an action or method requests rendering. Receives original context with
`data` replaced by the callback's map. Return `zev_view:result/0` from
`zev_view:template/3` or `zev_view:view/2`, or rendered byte iodata inheriting the
pipeline layout. Escape ordinary dynamic text. Required even when some callback
branches return direct responses.
""".
-callback render(zev_http:context()) -> zev_view:result() | iodata().
-optional_callbacks([get/1, head/1, post/1, put/1, patch/1, delete/1, options/1]).
