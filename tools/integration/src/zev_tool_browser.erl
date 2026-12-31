%% Browser and stream tests run with Deno from tools/browser, pinned by its lockfile.
-module(zev_tool_browser).
-export([command/3, env/1, run/6, start/5]).

%% An explicit config keeps the pinned imports and lockfile even when a test
%% runs inside a generated app. Callers state the permissions each test needs:
%% browser tests start processes, so they take ["-A"]; pure tests take less.
command(Root, Test, Permissions) ->
    Tests = filename:join(Root, "tools/browser"),
    ["deno", "test", "--config", filename:join(Tests, "deno.json"), "--frozen" | Permissions]
        ++ [filename:join(Tests, Test)].

%% With the lifeline, a test exits when its stdin closes, so Playwright can
%% close its browsers even if the test process itself is never signalled.
env(Env) -> [{"ZEV_TEST_LIFELINE", "1"}, {"NO_COLOR", "1"} | Env].

run(Root, Test, Permissions, Cwd, Env, Timeout) ->
    zev_tool_distribution:run(command(Root, Test, Permissions), Cwd, env(Env), Timeout).

%% Restart journeys poll the browser process while handling control-file signals.
start(Root, Test, Permissions, Cwd, Env) ->
    zev_tool_process:start(command(Root, Test, Permissions), #{cwd => Cwd, env => env(Env)}).
