-module(zev_tool_distribution_tests).
-include_lib("eunit/include/eunit.hrl").

lock_format_test() -> zev_tool_files:temporary(fun(Work) ->
    Path = filename:join(Work, "rebar.lock"),
    Write = fun(Locks) -> ok = zev_tool_files:write(Path, io_lib:format("~tp.~n[].~n", [{"1.2.0", Locks}])) end,
    Write([{<<"zev">>, {pkg, <<"zev">>, <<"1.0.0">>}, 0}, {<<"zev_http">>, {pkg, <<"zev_http">>, <<"1.0.1">>}, 2},
        {<<"cowboy">>, {pkg, <<"cowboy">>, <<"2.19.0">>}, 1}]),
    ?assertEqual([{"zev", "1.0.0"}, {"zev_http", "1.0.1"}], zev_tool_distribution:locked_versions(Work)),
    %% A Ze'ev dependency with an unexpected source must fail, not disappear.
    Write([{<<"zev">>, {git_subdir, "url", {ref, "abc"}, "apps/zev"}, 0}]),
    ?assertException(error, {badmatch, _}, zev_tool_distribution:locked_versions(Work))
end).

closure_test() -> zev_tool_files:temporary(fun(Work) ->
    Base = filename:join(Work, "_build/default/lib"),
    [ok = zev_tool_files:write(filename:join([Base, Name, "ebin", Name ++ ".app"]),
        io_lib:format("{application, ~s, []}.~n", [Name])) || Name <- ["zev_consumer", "cowboy", "zev", "zev_http"]],
    Lock = fun(Pins) -> ok = zev_tool_files:write(filename:join(Work, "rebar.lock"), io_lib:format("~tp.~n",
        [[{list_to_binary(Name), {pkg, list_to_binary(Name), list_to_binary(V)}, 0} || {Name, V} <- Pins]]))
    end,
    Expected = ["cowboy", "zev", "zev_consumer", "zev_http"],
    Lock([{"zev", "abc"}, {"zev_http", "abc"}]),
    ?assertEqual(ok, zev_tool_distribution:closure(Work, Expected)),
    %% Extra applications, unlocked Ze'ev applications, and split versions all fail.
    ?assertError({badmatch, _}, zev_tool_distribution:closure(Work, Expected -- ["cowboy"])),
    Lock([{"zev", "abc"}]),
    ?assertError({badmatch, _}, zev_tool_distribution:closure(Work, Expected)),
    Lock([{"zev", "abc"}, {"zev_http", "def"}]),
    ?assertError({badmatch, _}, zev_tool_distribution:closure(Work, Expected))
end).

application_terms_test() -> zev_tool_files:temporary(fun(Work) ->
    Base = filename:join(Work, "_build/default/lib"),
    ok = zev_tool_files:write(filename:join(Base, "zev/apps/zev/ebin/zev.app"),
        <<"{application, zev, [{vsn, \"1\"}]}.\n">>),
    Extra = filename:join(Base, "erlexec/ebin/erlexec.app"),
    ok = zev_tool_files:write(Extra, <<"{application, erlexec, []}.\n">>),
    ?assertEqual(["erlexec", "zev"], zev_tool_distribution:apps(Work)),
    ok = zev_tool_files:write(Extra, <<"not_an_application.\n">>),
    ?assertException(error, {badmatch, _}, zev_tool_distribution:apps(Work))
end).
