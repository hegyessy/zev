-module(zev_supabase_web_storage_tests).
-include_lib("eunit/include/eunit.hrl").

configuration_test() -> with_environment(fun() ->
    Memory = zev_supabase_web:from_env(#{authority => storage_auth, env => provider_env()}),
    ?assertEqual(memory, zev_supabase_web:browser_store(Memory)),
    ?assertEqual(ok, zev_supabase_web:start_storage(Memory)),
    ?assertEqual(ok, zev_supabase_web:install_storage(Memory)),
    ?assertNot(lists:keymember(mnesia, 1, application:which_applications())),
    Env = (provider_env())#{~"SESSION_STORE" => ~"mnesia", ~"SESSION_DATA_DIR" => ~"/tmp/unused-storage-test",
        ~"SUPABASE_TOKEN_KEY" => base64:encode(binary:copy(<<4>>, 32))},
    Options = #{authority => storage_auth, session_table => storage_browser, env => Env},
    Durable = zev_supabase_web:from_env(Options),
    ?assertEqual({zev_session_mnesia, storage_browser}, zev_supabase_web:browser_store(Durable)),
    [#{start := {zev_session_mnesia, start_link, [#{table := storage_browser}]}},
        #{start := {zev_supabase_sessions, start_link, [AuthorityOptions]}}] = zev_supabase_web:children(Durable),
    ?assertMatch(#{store := {mnesia, #{table := storage_auth, key := _}}}, AuthorityOptions),
    Printed = iolist_to_binary(io_lib:format("~tp", [Durable])),
    ?assertEqual(nomatch, binary:match(Printed, maps:get(~"SUPABASE_TOKEN_KEY", Env))),
    ?assertError({invalid_environment, ~"SESSION_STORE", session_table_required},
        zev_supabase_web:from_env(maps:remove(session_table, Options))),
    ?assertError({invalid_environment, ~"SESSION_STORE", distinct_local_authority_required},
        zev_supabase_web:from_env(Options#{session_table => storage_auth})),
    ?assertError({invalid_environment, ~"SESSION_DATA_DIR", required},
        zev_supabase_web:from_env(Options#{env => maps:remove(~"SESSION_DATA_DIR", Env)})),
    ?assertError({invalid_environment, ~"SUPABASE_TOKEN_KEY", required},
        zev_supabase_web:from_env(Options#{env => maps:remove(~"SUPABASE_TOKEN_KEY", Env)})),
    ?assertError({invalid_environment, ~"SUPABASE_TOKEN_KEY", expected_base64_32_bytes},
        zev_supabase_web:from_env(Options#{env => Env#{~"SUPABASE_TOKEN_KEY" => ~"invalid.private.key"}})),
    ?assertError({invalid_environment, ~"SESSION_STORE", expected_memory_or_mnesia},
        zev_supabase_web:from_env(Options#{env => Env#{~"SESSION_STORE" => ~"unknown"}})),
    Local = zev_supabase_web:from_env(#{verify => fun(_, _) -> error end, session_table => storage_browser,
        env => Env#{~"SUPABASE_SECRET_KEY" => ~"sb_secret_synthetic", ~"SUPABASE_TOKEN_KEY" => ~"unused.invalid"}}),
    ?assertEqual({zev_session_mnesia, storage_browser}, zev_supabase_web:browser_store(Local)),
    ?assertEqual(1, length(zev_supabase_web:children(Local)))
end).

key_file_test() -> with_environment(fun() ->
    Path = filename:join("/tmp", "zev-web-key-test-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Env = (provider_env())#{~"SESSION_STORE" => ~"mnesia", ~"SESSION_DATA_DIR" => ~"/tmp/unused-storage-test",
        ~"SUPABASE_TOKEN_KEY_FILE" => list_to_binary(Path)},
    Options = #{authority => storage_auth, session_table => storage_browser, env => Env},
    try
        ?assertError({invalid_environment, ~"SUPABASE_TOKEN_KEY_FILE", {secret_file, unreadable}},
            zev_supabase_web:from_env(Options)),
        ok = file:write_file(Path, <<(base64:encode(binary:copy(<<6>>, 32)))/binary, "\r\n">>),
        ?assertEqual({zev_session_mnesia, storage_browser}, zev_supabase_web:browser_store(zev_supabase_web:from_env(Options))),
        ?assertError({invalid_environment, ~"SUPABASE_TOKEN_KEY", conflicting_sources},
            zev_supabase_web:from_env(Options#{env => Env#{~"SUPABASE_TOKEN_KEY" => base64:encode(binary:copy(<<7>>, 32))}})),
        ok = file:write_file(Path, ~"private.invalid.key\n"),
        ?assertError({invalid_environment, ~"SUPABASE_TOKEN_KEY", expected_base64_32_bytes}, zev_supabase_web:from_env(Options)),
        ok = file:write_file(Path, binary:copy(~"x", 65537)),
        ?assertError({invalid_environment, ~"SUPABASE_TOKEN_KEY_FILE", {secret_file, too_large}}, zev_supabase_web:from_env(Options))
    after file:delete(Path) end
end).

explicit_storage_lifecycle_test_() ->
    [fun() -> storage_lifecycle(Name) end || Name <- ["ascii", "caf" ++ [16#E9, 16#65E5]]].

storage_lifecycle(Name) -> with_environment(fun() ->
    Root = filename:join("/tmp", "zev-web-storage-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Unicode = filename:join(Root, Name),
    Encoded = unicode:characters_to_binary(Unicode),
    Legacy = binary_to_list(Encoded),
    Directory = case file:native_name_encoding() of utf8 -> Unicode; latin1 -> Legacy end,
    {ok, _} = application:ensure_all_started(crypto),
    _ = application:load(mnesia), Previous = application:get_env(mnesia, dir),
    Env = (provider_env())#{~"SESSION_STORE" => ~"mnesia", ~"SESSION_DATA_DIR" => Encoded,
        ~"SUPABASE_TOKEN_KEY" => base64:encode(binary:copy(<<5>>, 32))},
    Connection = zev_supabase_web:from_env(#{authority => storage_auth, session_table => storage_browser, env => Env}),
    ok = file:make_dir(Root),
    try
        case Directory of
            Legacy -> ok;
            _ ->
                ok = file:make_dir(Legacy),
                ?assertError({supabase_web_storage, directory_conflict}, zev_supabase_web:start_storage(Connection)),
                ?assertNot(filelib:is_dir(Directory)),
                ok = file:make_dir(Directory),
                ?assertError({supabase_web_storage, directory_conflict}, zev_supabase_web:install_storage(Connection)),
                ?assertNot(lists:keymember(mnesia, 1, application:which_applications())),
                ok = file:del_dir(Legacy)
        end,
        ok = zev_supabase_web:start_storage(Connection),
        ?assertEqual(Directory, mnesia:system_info(directory)),
        ?assertEqual([schema], mnesia:system_info(tables)),
        Different = zev_supabase_web:from_env(#{authority => storage_auth, session_table => storage_browser,
            env => Env#{~"SESSION_DATA_DIR" => unicode:characters_to_binary(Unicode ++ "-other")}}),
        ?assertError({supabase_web_storage, directory_conflict}, zev_supabase_web:start_storage(Different)),
        ok = zev_supabase_web:install_storage(Connection),
        ?assert(lists:member(storage_browser, mnesia:system_info(tables))),
        ?assert(lists:member(storage_auth, mnesia:system_info(tables))),
        ok = zev_supabase_web:install_storage(Connection),
        Client = zev_supabase:new(#{url => ~"https://app.test", key => ~"sb_publishable_test"}),
        Direct = zev_supabase_web:new(#{client => Client, authority => direct_tokens,
            authority_options => #{store => {mnesia, #{table => direct_tokens,
                key => crypto:strong_rand_bytes(32)}}}}),
        ok = zev_supabase_web:install_storage(Direct),
        ok = zev_supabase_web:install_storage(Direct),
        ?assert(lists:member(direct_tokens, mnesia:system_info(tables))),
        [DirectChild] = zev_supabase_web:children(Direct),
        gen_server:stop(child(DirectChild)),
        [BrowserChild, AuthorityChild] = zev_supabase_web:children(Connection),
        Browser = child(BrowserChild), Auth = child(AuthorityChild),
        try
            Key = {~"storage_test", crypto:hash(sha256, ~"cookie")},
            ?assertMatch({ok, _}, zev_session_mnesia:request(Browser,
                {create, Key, #{marker => ~"survives"}, binary:copy(~"A", 64)})),
            gen_server:stop(Browser),
            Browser2 = child(BrowserChild),
            try ?assertMatch({ok, #{data := #{marker := ~"survives"}}}, zev_session_mnesia:request(Browser2, {load, Key}))
            after gen_server:stop(Browser2) end
        after
            case is_process_alive(Browser) of true -> gen_server:stop(Browser); false -> ok end,
            gen_server:stop(Auth)
        end
    after
        application:stop(mnesia),
        case Previous of {ok, Value} -> application:set_env(mnesia, dir, Value); undefined -> application:unset_env(mnesia, dir) end,
        file:del_dir_r(Root)
    end
end).

child(#{start := {Module, Function, Arguments}}) -> {ok, Pid} = apply(Module, Function, Arguments), Pid.
provider_env() -> #{~"SUPABASE_URL" => ~"https://localhost:1", ~"SUPABASE_PUBLISHABLE_KEY" => ~"sb_publishable_synthetic"}.
with_environment(Fun) ->
    Keys = ["SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEY", "SUPABASE_SECRET_KEY", "SESSION_STORE", "SESSION_DATA_DIR", "SUPABASE_TOKEN_KEY", "SUPABASE_TOKEN_KEY_FILE"],
    Previous = [{Key, os:getenv(Key)} || Key <- Keys],
    try [os:unsetenv(Key) || Key <- Keys], Fun()
    after [case Value of false -> os:unsetenv(Key); _ -> os:putenv(Key, Value) end || {Key, Value} <- Previous] end.
