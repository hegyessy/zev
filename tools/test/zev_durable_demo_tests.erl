-module(zev_durable_demo_tests).
-include_lib("eunit/include/eunit.hrl").

preparation_refuses_existing_paths_and_missing_checkouts_test() ->
    Base = case os:getenv("TMPDIR") of false -> "/tmp"; Value -> Value end,
    Root = filename:join(Base, "zev durable demo " ++ os:getpid() ++ " " ++
        integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Root),
    App = filename:join(Root, "demo"),
    try
        ?assertError("Run rebar3 compile in the framework checkout first.",
            zev_durable_demo:prepare(Root, App, true)),
        ?assertNot(filelib:is_dir(App)),
        ok = file:write_file(App, <<"keep my existing file">>),
        ?assertError({refusing_to_overwrite, App}, zev_durable_demo:prepare(Root, App, false)),
        ?assertEqual({ok, <<"keep my existing file">>}, file:read_file(App)),
        ok = file:delete(App), ok = file:make_symlink("missing", App),
        ?assertError({refusing_to_overwrite, App}, zev_durable_demo:prepare(Root, App, false)),
        ?assertEqual({ok, "missing"}, file:read_link(App))
    after ok = file:del_dir_r(Root) end.
