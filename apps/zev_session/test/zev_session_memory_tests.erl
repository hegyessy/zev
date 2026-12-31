-module(zev_session_memory_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zev_session/include/zev_session_store_contract.hrl").

contract_test_() -> tests(fun(Options) ->
    {ok, Pid} = zev_session_memory:start_link(Options),
    {zev_session_memory, Pid, fun() -> gen_server:stop(Pid) end}
end).

outage_and_restart_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    Key = {<<"app">>, crypto:hash(sha256, <<"id">>)},
    {ok, _} = zev_session_memory:request(Pid, {create, Key, #{secret => <<"private">>}, binary:copy(<<"A">>, 64)}),
    Status = iolist_to_binary(io_lib:format("~p", [sys:get_status(Pid)])),
    ?assertEqual(nomatch, binary:match(Status, <<"private">>)),
    gen_server:stop(Pid),
    ?assertEqual({error, unavailable}, zev_session_memory:request(Pid, {load, Key})),
    {ok, Other} = zev_session_memory:start_link(#{}),
    try ?assertEqual(not_found, zev_session_memory:request(Other, {load, Key}))
    after gen_server:stop(Other) end.

expired_queued_mutation_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    Key = {<<"app">>, crypto:hash(sha256, <<"id">>)},
    try
        Deadline = erlang:monotonic_time(millisecond) - 1,
        ?assertEqual({error, unavailable}, gen_server:call(Pid,
            {request, Deadline, {create, Key, #{}, binary:copy(<<"A">>, 64)}})),
        ?assertEqual(not_found, zev_session_memory:request(Pid, {load, Key}))
    after gen_server:stop(Pid) end.

bounded_cleanup_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{idle_timeout_ms => 10, cleanup_interval_ms => 10}),
    try
        [zev_session_memory:request(Pid, {create,
            {<<"app">>, crypto:hash(sha256, integer_to_binary(N))}, #{}, binary:copy(<<"A">>, 64)}) || N <- lists:seq(1, 200)],
        timer:sleep(80),
        ?assertEqual(0, map_size(maps:get(rows, sys:get_state(Pid))))
    after gen_server:stop(Pid) end.

small_binary_does_not_retain_request_body_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{max_data_bytes => 128}),
    Key = {<<"app">>, crypto:hash(sha256, <<"id">>)},
    LargeBody = binary:copy(<<"x">>, 1048576),
    SmallPart = binary:part(LargeBody, 0, 65),
    try
        {ok, #{data := #{part := Stored}}} = zev_session_memory:request(Pid,
            {create, Key, #{part => SmallPart}, binary:copy(<<"A">>, 64)}),
        ?assertEqual(SmallPart, Stored),
        ?assert(binary:referenced_byte_size(Stored) =< 128)
    after gen_server:stop(Pid) end.

queued_credentials_are_hidden_from_runtime_inspection_test() ->
    {ok, Pid} = zev_session_memory:start_link(#{}),
    try
        ok = sys:suspend(Pid),
        Pid ! {credentials, <<"do-not-report-this">>},
        ?assertEqual({messages, []}, process_info(Pid, messages)),
        ?assertEqual({dictionary, []}, process_info(Pid, dictionary)),
        ok = sys:resume(Pid)
    after gen_server:stop(Pid) end.
