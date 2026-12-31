-module(zev_app).
-moduledoc """
Behaviour describing a Ze'ev application.

Implement `routes/0`; optionally add `config/0` and worker `children/0`.
Start through `zev` or set `zev_application` in the owner's `.app.src`.
Callbacks return configuration/child specifications without starting processes.

Optional `database/0` configures explicit `zev db` maintenance; it does not open
a database during ordinary startup.
""".
-compile(warn_missing_doc).

-doc """
Returns a list of `{Method, Path, Handler}` or
`{Method, Path, Middleware, Handler}` declarations for `zev_web:compile/1`:
method atom/uppercase binary and binary path. The bundle
also resolves view/content declarations and adds static routes.
Runs during startup, compilation, and inspection; resource reload reuses
startup declarations.
""".
-callback routes() -> [tuple()].
-doc """
Returns configuration overrides; omission uses defaults. Precedence/merging:
`zev:config/2`. Validation precedes worker startup. Read environment explicitly
here; resolved values persist for the site's lifetime.
""".
-callback config() -> map().
-doc """
Returns worker child specifications; omission means no workers. Starts them in
list order before owned session store, resources, and listener under the site's
`one_for_one` supervisor. The parent owns their lifetime; `zev:compile/2` and
resource reload neither start nor restart them.
""".
-callback children() -> [supervisor:child_spec()].
-doc """
Returns `{Adapter, Config}` for explicit `zev db` maintenance; adapter requires
`maintenance/3`. Not used to open databases at startup; declare runtime storage
workers in `children/0`. Omission makes database commands report missing configuration.
""".
-callback database() -> {module(), map()}.
-optional_callbacks([config/0, children/0, database/0]).
