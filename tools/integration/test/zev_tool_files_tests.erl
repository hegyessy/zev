-module(zev_tool_files_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

copy_preserves_permissions_and_symlinks_test() ->
    zev_tool_files:temporary(fun(Root) ->
        Source = filename:join(Root, "source"), Target = filename:join(Root, "copied"),
        Script = filename:join(Source, "script"),
        ok = zev_tool_files:write(Script, <<"#!/bin/sh\nexit 0\n">>),
        ok = file:change_mode(Script, 8#755),
        ok = file:make_symlink("script", filename:join(Source, "alias")),
        ok = zev_tool_files:copy(Source, Target),
        ?assertEqual(zev_tool_files:read(Script), zev_tool_files:read(filename:join(Target, "script"))),
        {ok, Info} = file:read_file_info(filename:join(Target, "script")),
        ?assertEqual(8#755, Info#file_info.mode band 8#777),
        ?assertEqual({ok, "script"}, file:read_link(filename:join(Target, "alias")))
    end).

replace_requires_one_anchor_test() ->
    zev_tool_files:temporary(fun(Root) ->
        Path = filename:join(Root, "rebar.config"),
        ok = zev_tool_files:write(Path, <<"{deps, [\n]}.\n">>),
        ok = zev_tool_files:replace(Path, <<"{deps, [">>, <<"{deps, [\n    dep,">>),
        ?assertEqual(<<"{deps, [\n    dep,\n]}.\n">>, zev_tool_files:read(Path)),
        %% Template drift must fail instead of silently skipping the edit.
        ?assertError({badmatch, _}, zev_tool_files:replace(Path, <<"{relx, [">>, <<"changed">>)),
        ?assertError({badmatch, _}, zev_tool_files:replace(Path, <<"dep">>, <<"changed">>)),
        ?assertEqual(<<"{deps, [\n    dep,\n]}.\n">>, zev_tool_files:read(Path))
    end).

copy_custom_exclusions_apply_recursively_test() ->
    zev_tool_files:temporary(fun(Root) ->
        Source = filename:join(Root, "source"), Target = filename:join(Root, "copied"),
        [ok = zev_tool_files:write(filename:join(Source, Path), <<"keep source">>) ||
            Path <- ["src/module.erl", "nested/Mnesia.node/schema.DAT", "_checkouts/dep/file"]],
        Ignore = fun(Name) -> Name =:= "_checkouts" orelse lists:prefix("Mnesia", Name) end,
        ok = zev_tool_files:copy(Source, Target, Ignore),
        ?assertEqual(<<"keep source">>, zev_tool_files:read(filename:join(Target, "src/module.erl"))),
        ?assertNot(filelib:is_dir(filename:join(Target, "nested/Mnesia.node"))),
        ?assertNot(filelib:is_dir(filename:join(Target, "_checkouts"))),
        ?assert(filelib:is_file(filename:join(Source, "nested/Mnesia.node/schema.DAT")))
    end).
