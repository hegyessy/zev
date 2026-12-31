-module(zev_sse_check).
-export([check/1]).

check(Root) -> zev_tool_files:temporary(fun(Work) ->
    Env = [{"REBAR_CACHE_DIR", filename:join(Root, ".rebar3")} | zev_tool_git:environment("SSE Prototype Test")],
    zev_tool_browser:run(Root, "stream_lifecycle_test.ts", ["--allow-read"], Root, Env, 180000),
    Local = zev_tool_guide:fixture(Root, Work, "SSE Reload Test"),
    [begin
        BrowserWork = filename:join(Work, Browser), ok = file:make_dir(BrowserWork),
        ct:pal("Testing development reload in ~s", [Browser]),
        zev_reload_check:check(Root, BrowserWork, [{"ZEV_TEST_BROWSERS", Browser} | Local])
    end || Browser <- ["chromium", "webkit"]]
end).
