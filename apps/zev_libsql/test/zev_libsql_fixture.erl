%% Only the disposable sqld fixture exposes its admin port. Each test owns a
%% fresh namespace; all are removed together when the script deletes sqld.
-module(zev_libsql_fixture).
-export([options/0, temporary/2]).

options() ->
    {ok, _} = application:ensure_all_started(inets),
    Name = "test" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(10), lowercase)),
    Admin = "http://127.0.0.1:" ++ os:getenv("ZEV_TEST_LIBSQL_ADMIN_PORT"),
    URL = Admin ++ "/v1/namespaces/" ++ Name ++ "/create",
    Header = {"authorization", "Basic " ++ os:getenv("ZEV_TEST_LIBSQL_ADMIN")},
    {ok, {{_, 200, _}, _, _}} = httpc:request(post, {URL, [Header], "application/json", "{}"},
                                              [{timeout, 3000}, {autoredirect, false}], []),
    Origin = "http://" ++ Name ++ ".localhost:" ++ os:getenv("ZEV_TEST_LIBSQL_PORT"),
    #{url => list_to_binary(Origin), token_env => "ZEV_TEST_LIBSQL_TOKEN"}.

temporary(Models, Test) ->
    {ok, S} = zev_store:open(zev_libsql, options(), Models),
    try
        ok = zev_store:migrate(S),
        Test(S)
    after zev_store:close(S) end.
