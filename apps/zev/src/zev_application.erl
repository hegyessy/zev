%% Reusable OTP application callback; no app-specific *_app or *_sup modules.
%% In the owning .app.src: {applications, [kernel, stdlib, zev]},
%%                        {mod, {zev_application, my_app_module}}.
-module(zev_application).
-moduledoc """
OTP application callback for a `zev_app` module.

In `src/my_app.app.src`, include `zev` in `applications` and set
`{mod, {zev_application, my_app}}`. OTP starts the site supervisor and owns
shutdown; `my_app` supplies routes, configuration, and optional workers.
No application-specific callback/supervisor is needed without another
supervision layer.

Start/stop the owner normally, e.g. `application:ensure_all_started(my_app)` and
`application:stop(my_app)`.
""".
-compile(warn_missing_doc).
-behaviour(application).
-export([start/2, stop/1]).

-doc """
Starts the site supervisor; returns its startup result. OTP supplies start type
and configured application module. Dependencies must already run, normally
arranged by the OTP application controller.
""".
start(_Type, Module) -> zev_site_sup:start_link(Module, #{}).
-doc "OTP shutdown callback; returns `ok` after the application's supervision tree stops.".
stop(_State) -> ok.
