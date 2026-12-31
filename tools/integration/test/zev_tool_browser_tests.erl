-module(zev_tool_browser_tests).
-include_lib("eunit/include/eunit.hrl").

command_test() ->
    %% Tests always load the checkout's pinned config, whatever the working
    %% directory, with exactly the permissions the caller names.
    ?assertEqual(["deno", "test", "--config", "/checkout/tools/browser/deno.json", "--frozen", "-A",
        "/checkout/tools/browser/tailwind_test.ts"],
        zev_tool_browser:command("/checkout", "tailwind_test.ts", ["-A"])),
    ?assertEqual(["deno", "test", "--config", "/checkout/tools/browser/deno.json", "--frozen", "--allow-read",
        "/checkout/tools/browser/stream_lifecycle_test.ts"],
        zev_tool_browser:command("/checkout", "stream_lifecycle_test.ts", ["--allow-read"])).

env_test() ->
    ?assertEqual([{"ZEV_TEST_LIFELINE", "1"}, {"NO_COLOR", "1"}, {"ZEV_TEST_BASE", "http://127.0.0.1:1"}],
        zev_tool_browser:env([{"ZEV_TEST_BASE", "http://127.0.0.1:1"}])).
