-module(zev_supabase_configuration_tests).
-include_lib("eunit/include/eunit.hrl").

-define(SECRET, ~"synthetic-private-configuration-secret").

client_diagnostics_test() ->
    Base = client_options(),
    Cases = [
        {?SECRET, options, expected_map},
        {Base#{?SECRET => ?SECRET}, options, unknown_keys},
        {Base#{'synthetic-private-configuration-secret' => ?SECRET}, options, unknown_keys},
        {Base#{{?SECRET, ?SECRET} => ?SECRET}, options, unknown_keys},
        {maps:remove(url, Base), url, required},
        {maps:remove(key, Base), key, required},
        {Base#{url => [?SECRET]}, url, expected_https_origin},
        {Base#{url => ~"https://[synthetic-private-configuration-secret"}, url, expected_https_origin},
        {Base#{url => ~"https://private:synthetic-private-configuration-secret@example.test"}, url, expected_https_origin},
        {Base#{url => ~"https://example.test/synthetic-private-configuration-secret"}, url, expected_https_origin},
        {Base#{url => ~"https://example.test:synthetic-private-configuration-secret"}, url, expected_https_origin},
        {Base#{key => ?SECRET}, key, expected_supabase_key},
        {Base#{timeout => ?SECRET}, timeout, expected_positive_integer},
        {Base#{max_body => 0}, max_body, expected_positive_integer},
        {Base#{cacerts => []}, cacerts, expected_nonempty_binary_list},
        {Base#{cacerts => [?SECRET | ?SECRET]}, cacerts, expected_nonempty_binary_list},
        {Base#{cacerts => [?SECRET], cacertfile => ?SECRET}, cacerts, {conflicts_with, cacertfile}},
        {Base#{cacertfile => ?SECRET}, cacertfile, expected_existing_pem_path},
        {Base#{cacertfile => [?SECRET | ?SECRET]}, cacertfile, expected_existing_pem_path},
        {Base#{cacertfile => [16#110000, ?SECRET]}, cacertfile, expected_existing_pem_path},
        {Base#{cacertfile => <<"synthetic-private-configuration-secret", 0>>}, cacertfile, expected_existing_pem_path}
    ],
    lists:foreach(fun({Options, Key, Reason}) ->
        assert_safe_error({invalid_option, supabase, Key, Reason}, fun() -> zev_supabase:new(Options) end)
    end, Cases).

valid_client_configuration_test() ->
    Base = client_options(),
    ?assertEqual(publishable, zev_supabase:key_type(zev_supabase:new(Base))),
    Secret = zev_supabase:new(Base#{url => ~"https://[::1]:8443/", key => ~"sb_secret_private",
        timeout => 1, max_body => 1, cacerts => [~"test DER bytes"]}),
    ?assertEqual(secret, zev_supabase:key_type(Secret)),
    ?assertMatch(#{host := ~"::1", port := 8443, timeout := 1, max_body := 1}, Secret),
    ?assertEqual(nomatch, binary:match(iolist_to_binary(io_lib:format("~p", [Secret])), ~"sb_secret_private")),
    CertFile = filename:join([filename:dirname(?FILE), "fixtures", "ca.crt"]),
    ?assert(is_map(zev_supabase:new(Base#{cacertfile => CertFile}))),
    ?assert(is_map(zev_supabase:new(Base#{cacertfile => unicode:characters_to_binary(CertFile)}))).

session_diagnostics_test() ->
    Base = #{client => opaque_client},
    Cases = [
        {?SECRET, options, expected_map},
        {Base#{?SECRET => ?SECRET}, options, unknown_keys},
        {#{}, client, required},
        {Base#{name => ?SECRET}, name, expected_local_or_via_name},
        {Base#{name => {via, ?SECRET, ?SECRET}}, name, expected_local_or_via_name},
        {Base#{store => ?SECRET}, store, expected_memory_or_mnesia},
        {Base#{store => {mnesia, ?SECRET}}, {store, options}, expected_map},
        {Base#{store => {mnesia, #{?SECRET => ?SECRET}}}, {store, options}, unknown_keys},
        {Base#{store => {mnesia, #{'synthetic-private-configuration-secret' => ?SECRET}}}, {store, options}, unknown_keys},
        {Base#{store => {mnesia, #{key => ?SECRET}}}, {store, table}, required},
        {Base#{store => {mnesia, #{table => schema, key => ?SECRET}}}, {store, table}, expected_table_atom},
        {Base#{store => {mnesia, #{table => test_tokens}}}, {store, key}, required},
        {Base#{store => {mnesia, #{table => test_tokens, key => ?SECRET}}}, {store, key}, expected_32_byte_key},
        {Base#{name => different_name, store => {mnesia, #{table => test_tokens, key => <<0:256>>}}}, name, expected_store_table_name}
    ] ++ [{Base#{Key => ?SECRET}, Key, expected_positive_integer} ||
        Key <- [idle_timeout_ms, absolute_timeout_ms, max_sessions, refresh_timeout_ms, cleanup_interval_ms]],
    lists:foreach(fun({Options, Key, Reason}) ->
        Expected = {invalid_option, supabase_sessions, Key, Reason},
        assert_safe_error(Expected, fun() -> zev_supabase_sessions:child_spec(Options) end),
        assert_safe_error(Expected, fun() -> zev_supabase_sessions:start_link(Options) end),
        assert_safe_error(Expected, fun() -> zev_supabase_sessions:install(Options) end)
    end, Cases),
    assert_safe_error({invalid_option, supabase_sessions, store, expected_mnesia_store},
        fun() -> zev_supabase_sessions:install(Base) end).

session_key_callback_diagnostics_test() ->
    lists:foreach(fun(Reveal) ->
        Options = #{client => opaque_client, store => {mnesia, #{table => test_tokens, key => Reveal}}},
        assert_safe_error({invalid_option, supabase_sessions, {store, key}, expected_32_byte_key},
            fun() -> zev_supabase_sessions:child_spec(Options) end)
    end, [fun() -> ?SECRET end, fun() -> error(?SECRET) end,
        fun() -> throw(?SECRET) end, fun() -> exit(?SECRET) end,
        fun() -> erlang:error({?SECRET, #{?SECRET => ?SECRET}}, [?SECRET]) end]).

valid_opaque_session_configuration_test() ->
    %% An authority owns an opaque client; construction never inspects its fields.
    Base = #{client => opaque_client},
    Spec = zev_supabase_sessions:child_spec(Base),
    ?assertMatch(#{id := zev_supabase_sessions, start := {zev_supabase_sessions, start_link, [_]}}, Spec),
    {_, _, [Config]} = maps:get(start, Spec),
    ?assertEqual(opaque_client, maps:get(client, Config)),
    ?assertEqual(memory, maps:get(store, Config)),
    ?assertEqual(1800000, maps:get(idle_timeout_ms, Config)),
    ?assertMatch(#{id := named_tokens}, zev_supabase_sessions:child_spec(Base#{name => named_tokens})),
    ?assertMatch(#{id := {via, test_registry, {arbitrary, name}}},
        zev_supabase_sessions:child_spec(Base#{name => {via, test_registry, {arbitrary, name}}})),
    {ok, Authority} = zev_supabase_sessions:start_link(Base),
    try ?assertEqual({error, unauthorized}, zev_supabase_sessions:access(Authority, ~"unknown"))
    after gen_server:stop(Authority) end,
    Key = crypto:hash(sha256, ?SECRET),
    ?assertEqual(32, byte_size(Key)),
    lists:foreach(fun(Value) ->
        Durable = zev_supabase_sessions:child_spec(Base#{store => {mnesia, #{table => test_tokens, key => Value}}}),
        {_, _, [DurableConfig]} = maps:get(start, Durable),
        ?assertEqual(test_tokens, maps:get(name, DurableConfig)),
        {mnesia, #{key := Reveal}} = maps:get(store, DurableConfig),
        ?assertEqual(Key, Reveal()),
        ?assertEqual(nomatch, binary:match(iolist_to_binary(io_lib:format("~p", [Durable])), Key)),
        ?assert(is_map(zev_supabase_sessions:child_spec(DurableConfig)))
    end, [Key, fun() -> Key end]).

runtime_credential_sanitization_test() ->
    Client = zev_supabase:new(client_options()),
    Poisoned = Client#{key => fun() -> error(?SECRET, [?SECRET]) end},
    assert_safe_error({invalid_supabase_config, configuration}, fun() -> zev_supabase:key_type(Poisoned) end),
    ?assertEqual({error, unavailable},
        zev_supabase:request(Poisoned, get, ~"/rest/v1/todos", [], anonymous, undefined)).

client_options() -> #{url => ~"https://example.test", key => ~"sb_publishable_private"}.

assert_safe_error(Expected, Work) ->
    try Work() of
        _ -> error(expected_configuration_failure)
    catch error:Reason:Stack ->
        ?assertEqual(Expected, Reason),
        Printed = iolist_to_binary(io_lib:format("~p ~p", [Reason, Stack])),
        Formatted = unicode:characters_to_binary(erl_error:format_exception(error, Reason, Stack)),
        ?assertEqual(nomatch, binary:match(Printed, ?SECRET)),
        ?assertEqual(nomatch, binary:match(Formatted, ?SECRET)),
        ?assertEqual(nomatch, binary:match(Formatted, ~"sb_publishable_private"))
    end.
