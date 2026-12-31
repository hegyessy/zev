%% A successful check leaves one local receipt. GitHub still owns release state.
-module(zev_release_evidence).
-moduledoc false.
-include_lib("kernel/include/file.hrl").
-export([run/5, installation/1]).

-doc false.
run(C, Root, Stage, Extra, Checks) ->
    Start = now_ms(),
    Names = [Name || {Name, _, _} <- Checks],
    io:format("Planned ~p checks (~B): ~ts~n", [Stage, length(Names), lists:join(", ", Names)]),
    try
        Commit = clean(C, Root),
        require(Commit =:= maps:get(expected, C, maps:get(revision, Extra, Commit)),
            "Checkout differs from the expected release commit"),
        Plan = #{~"version" := V} = zev_release_files:read_plan(Root),
        Project = maps:get(project, C, Root),
        Directory = filename:join([Project, "_build/release-evidence", binary_to_list(V)]),
        Runner = runner(Project),
        case Project =:= Root orelse Runner =:= runner(Root) of
            true -> ok;
            false when Stage =:= candidate ->
                error({release, ~"Use the reviewed release tooling before tagging"});
            false ->
                %% A merged fix to the local runner can recover an installation
                %% without moving the published tag or reusing its old checks.
                Head = clean(C, Project),
                #{status := Code} = zev_release:command(C,
                    ["git", "merge-base", "--is-ancestor", Commit, Head], Project, #{check => false}),
                require(Code =:= 0, "Use a checkout containing the published release")
        end,
        Tree = zev_release:git(C, Root, ["rev-parse", "HEAD^{tree}"]),
        io:format("Release ~ts, commit ~ts, tree ~ts~n", [V, Commit, Tree]),
        Force = maps:get(force, C, false),
        %% A failed forced retry must leave only newly completed results.
        case Force of
            true -> [discard(path(Directory, N)) || N <- Names ++ maps:get(invalidate, C, [])];
            false -> ok
        end,
        Tools = tools(C, Root, Stage),
        Base = #{schema => 1, status => passed, tree => Tree, plan => Plan, stage => Stage,
            runner => Runner, tools => Tools, inputs => Extra, required => [list_to_binary(N) || N <- Names]},
        Verify = fun() ->
            require(clean(C, Root) =:= Commit andalso runner(Project) =:= Runner,
                "Release checkout or tooling changed during validation")
        end,
        [check(path(Directory, Name), Base, Name, Definition, Run, Verify,
            Force, length(Names) - I) ||
            {I, {Name, Definition, Run}} <- lists:enumerate(Checks)],
        Verify()
    after
        io:format("Total ~p time: ~B ms~n", [Stage, now_ms() - Start])
    end.

runner(Project) ->
    Files = ["scripts/release", "scripts/zev_tooling.erl", "tools/src/zev_release_metadata.erl"] ++
        ["tools/integration/src/" ++ N ++ ".erl" || N <- ["zev_release", "zev_release_evidence",
            "zev_release_files", "zev_release_runner", "zev_tool_process", "zev_tool_browser"]],
    digest([{Name, zev_tool_files:read(filename:join(Project, Name))} || Name <- Files]).

clean(C, Root) ->
    require(zev_release:git(C, Root, ["status", "--porcelain", "--untracked-files=all"]) =:= <<>>,
        "Release checks require a clean checkout, including untracked files"),
    require(not lists:any(fun(P) -> filelib:is_dir(filename:join(Root, P)) end,
        ["_checkouts", "tools/_checkouts", "tools/integration/_checkouts"]),
        "Remove local rebar3 dependency overrides before release checks"),
    zev_release:git(C, Root, ["rev-parse", "HEAD"]).

path(Dir, Name) -> filename:join(Dir, Name ++ ".json").
discard(File) ->
    case file:delete(File) of
        ok -> ok;
        {error, enoent} -> ok;
        {error, _} -> error({release, iolist_to_binary(["Cannot invalidate ", File])})
    end.

check(File, Base, Name, Definition, Run, Verify, Force, Remaining) ->
    Start = now_ms(),
    Inputs = Base#{name => list_to_binary(Name)},
    Before = receipt(Inputs, Definition),
    Reason = case {Force, file:read_file(File)} of
        {true, _} -> "forced";
        {false, {ok, Before}} when is_binary(Before) -> reuse;
        {false, {error, enoent}} -> "no completed result";
        {false, {ok, Stale}} -> changed(Stale, Before);
        _ -> "unreadable result"
    end,
    case Reason of
        reuse -> io:format("Reused ~ts (matching completed result)~n", [Name]);
        _ ->
            io:format("Running ~ts (~ts)~n", [Name, Reason]),
            discard(File),
            %% Even a byte-identical rebuild needs its own installation tests.
            case Name of
                "brew-install" ->
                    [discard(path(filename:dirname(File), N)) || N <- ["brew-test", "brew-cli"]];
                _ -> ok
            end,
            try
                ok = Run(),
                Verify(),
                After = receipt(Inputs, Definition),
                require(is_binary(After) andalso (Name =:= "brew-install" orelse Before =:= After),
                    "Homebrew installation missing or changed during verification"),
                Temp = File ++ "." ++ os:getpid() ++ ".tmp",
                ok = zev_tool_files:write(Temp, After),
                ok = file:rename(Temp, File)
            catch Class:Error:Trace ->
                io:format("Stopped at ~ts after ~B ms, ~B remaining~n",
                    [Name, now_ms() - Start, Remaining + 1]),
                erlang:raise(Class, Error, Trace)
            end
    end,
    io:format("~ts: ~B ms, ~B remaining~n", [Name, now_ms() - Start, Remaining]).

%% Decode mismatches only to explain the decision. No partial matches.
changed(_, missing) -> "installation missing";
changed(Old, Expected) ->
    try
        Previous = json:decode(Old),
        Keys = [Key || {Key, Value} <- maps:to_list(json:decode(Expected)),
            maps:get(Key, Previous, undefined) =/= Value],
        case Keys of
            [] -> "invalid result";
            _ -> ["changed ", lists:join(", ", Keys)]
        end
    catch error:_ -> "invalid result" end.

%% Compare the complete, expected bytes.
%% The installed keg is an output of brew-install and an input to both tests.
receipt(Inputs, {Definition, Installed}) when is_function(Installed, 0) ->
    case Installed() of
        missing -> missing;
        Identity -> receipt(Inputs#{installation => Identity}, Definition)
    end;
receipt(Inputs, Definition) ->
    iolist_to_binary([json:encode(Inputs#{definition => digest(Definition)}, fun sorted/2), "\n"]).

%% Atom creation order can differ between the validate and publish VMs.
sorted(Map, Encode) when is_map(Map) ->
    json:encode_key_value_list(lists:sort(maps:to_list(Map)), Encode);
sorted(Value, Encode) -> json:encode_value(Value, Encode).

tools(#{tools := Probe}, Root, Stage) -> Probe(Root, Stage);
tools(C, Root, Stage) ->
    Version = fun(Args) ->
        #{stdout := Out} = zev_release:command(C, Args, Root, #{}),
        require(string:trim(Out) =/= <<>>, "Missing release tool version"),
        string:trim(Out)
    end,
    Env = ["PATH", "ERL_FLAGS", "ERL_AFLAGS", "ERL_ZFLAGS", "ERL_LIBS", "ERL_COMPILER_OPTIONS",
        "REBAR_CONFIG", "REBAR_PROFILE", "REBAR_BASE_DIR", "REBAR_GLOBAL_CONFIG_DIR",
        "CHROMIUM_EXECUTABLE", "PLAYWRIGHT_BROWSERS_PATH",
        "ZEV_TAILWIND_TEST_COMPILER", "ZEV_TAILWIND_SKIP", "ZEV_LEARNING_VISUALS", "ZEV_LIVE_VISUALS"],
    Otp = filename:join([code:root_dir(), "releases", erlang:system_info(otp_release), "OTP_VERSION"]),
    Common = #{otp => string:trim(zev_tool_files:read(Otp)),
        runtime => list_to_binary(erlang:system_info(system_version)),
        architecture => list_to_binary(erlang:system_info(system_architecture)),
        os => list_to_binary(io_lib:format("~p ~p", [os:type(), os:version()])),
        git => Version(["git", "--version"]), rebar => Version(["rebar3", "version"]),
        options => digest([{K, os:getenv(K)} || K <- Env]),
        overrides => digest([file:read_file(P) || K <- ["REBAR_CONFIG", "ZEV_TAILWIND_TEST_COMPILER"],
            P <- [os:getenv(K)], P =/= false])},
    case Stage of
        homebrew -> Common#{brew => Version(["brew", "--version"]), ruby => Version(["ruby", "--version"])};
        _ -> Common#{deno => Version(["deno", "--version"]), browsers => browsers(Version)}
    end.

browsers(Version) ->
    Code = """
        import {chromium, webkit} from 'playwright';
        import {launch} from './tools/browser/harness.ts';
        const versions = {};
        for (const engine of [chromium, webkit]) {
          const browser = await launch(engine);
          try { versions[engine.name()] = browser.version(); } finally { await browser.close(); }
        }
        console.log(JSON.stringify(versions));
        """,
    #{~"chromium" := Chromium, ~"webkit" := Webkit} = Versions =
        json:decode(Version(["deno", "eval", "--config", "tools/browser/deno.json", "--frozen", Code])),
    require(byte_size(Chromium) > 0 andalso byte_size(Webkit) > 0, "Missing browser versions"),
    Versions.

%% Hash the installed contents, including Homebrew's receipt, the scripts
%% referenced by bin/zev and any symlink destinations inside the keg.
-doc false.
installation(Prefix) ->
    try
        true = filelib:file_size(filename:join(Prefix, "INSTALL_RECEIPT.json")) > 0,
        Cli = zev_tool_files:read(filename:join(Prefix, "bin/zev")),
        {ok, Names} = file:list_dir(Prefix),
        digest({Prefix, file:read_link(Prefix), Cli, directory(Prefix, Names)})
    catch error:_ -> missing end.

directory(Path, Names) -> [{N, contents(filename:join(Path, N))} || N <- lists:sort(Names)].

contents(Path) ->
    {ok, #file_info{type = Type, mode = Mode}} = file:read_link_info(Path),
    case Type of
        symlink -> {ok, Link} = file:read_link(Path), {link, Link};
        directory -> {ok, Names} = file:list_dir(Path), {Mode, directory(Path, Names)};
        regular -> {Mode, digest(zev_tool_files:read(Path))}
    end.

digest(Term) -> binary:encode_hex(crypto:hash(sha256, term_to_binary(Term, [deterministic]))).
now_ms() -> erlang:monotonic_time(millisecond).
require(true, _) -> ok;
require(false, Reason) -> error({release, list_to_binary(Reason)}).
