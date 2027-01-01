%% Umbrella integration: exercise optional libraries through the public startup formatter.
%% zev itself must remain independently testable without Supabase or zev_live.
-module(zev_configuration_diagnostics_tests).
-include_lib("eunit/include/eunit.hrl").

credential_configuration_diagnostics_test_() ->
    Secret = ~"secret-configuration-payload",
    Base = #{url => ~"https://example.test", key => ~"sb_publishable_secret-configuration-payload"},
    Client = zev_supabase:new(Base),
    Cases = [
        {fun() -> zev_supabase:new(Base#{url => ~"https://secret-configuration-payload@example.test"}) end,
            ["supabase.url", "HTTPS origin", "/docs/supabase-existing/"]},
        {fun() -> zev_supabase:new(Base#{key => Secret}) end,
            ["supabase.key", "sb_publishable_", "Legacy JWT"]},
        {fun() -> zev_supabase:new(Base#{timeout => Secret}) end,
            ["supabase.timeout", "positive integer", "milliseconds"]},
        {fun() -> zev_supabase:new(Base#{cacerts => [Secret], cacertfile => Secret}) end,
            ["supabase.cacerts", "only one trust source", "cacertfile"]},
        {fun() -> zev_supabase:new(Base#{Secret => Secret}) end,
            ["supabase.options", "url", "key"]},
        {fun() -> zev_supabase_sessions:child_spec(#{client => Client, max_sessions => Secret}) end,
            ["supabase_sessions.max_sessions", "positive integer", "session count"]},
        {fun() -> zev_supabase_sessions:child_spec(#{client => Client, store => {mnesia, #{table => diagnostic_sessions, key => Secret}}}) end,
            ["supabase_sessions.store.key", "32 random bytes", "zero-argument function"]},
        {fun() ->
            Connection = zev_supabase_web:new(#{client => Client, authority => diagnostic_sessions,
                authority_options => #{store => {mnesia, #{table => other_sessions,
                    key => crypto:hash(sha256, Secret)}}}}),
            zev_supabase_web:children(Connection)
        end, ["supabase_sessions.name", "zev_supabase_web", "set authority to the store.table atom"]},
        {fun() -> zev_supabase_web:new(#{client => Client, authority => diagnostic_sessions, callback_url => Secret}) end,
            ["supabase_web.callback_url", "absolute HTTPS", "loopback"]},
        {fun() -> zev_supabase_web:new(#{client => Client, authority => diagnostic_sessions, authority_options => #{client => Secret}}) end,
            ["supabase_web.authority_options", "Remove client and name"]},
        {fun() -> zev_live:components(#{~"date" => #{module => ?MODULE, Secret => Secret}}) end,
            ["live.components", "only module and authorize", "/docs/live-components/"]},
        {fun() -> zev_live:components(#{~"date" => Secret}) end,
            ["live.components", "binary IDs"]},
        {fun() -> zev_live:components(#{~"date" => #{module => Secret}}) end,
            ["live.module", "mount/1", "render/1"]},
        {fun() -> zev_live:components(#{~"date" => #{module => ?MODULE, authorize => Secret}}) end,
            ["live.authorize", "fun(Ctx)", "Only true"]}
    ],
    [fun() ->
        try Constructor() of
            _ -> error(expected_configuration_failure)
        catch error:Reason:Stack ->
            ?assertMatch({invalid_option, _, _, _}, Reason),
            Message = zev_errors:format({error, Reason, Stack}),
            assert_contains(Message, Expected),
            ?assertEqual(nomatch, binary:match(Message, Secret)),
            ?assertEqual(nomatch, binary:match(term_to_binary(Reason), Secret)),
            Ordinary = unicode:characters_to_binary(erl_error:format_exception(error, Reason, Stack)),
            ?assertEqual(nomatch, binary:match(Ordinary, Secret))
        end
    end || {Constructor, Expected} <- Cases].

durable_web_authority_repair_test() ->
    Client = zev_supabase:new(#{url => ~"https://example.test", key => ~"sb_publishable_synthetic"}),
    Connection = zev_supabase_web:new(#{client => Client, authority => diagnostic_sessions,
        authority_options => #{store => {mnesia, #{table => diagnostic_sessions, key => <<0:256>>}}}}),
    [#{start := {zev_supabase_sessions, start_link, [Options]}}] = zev_supabase_web:children(Connection),
    ?assertEqual(diagnostic_sessions, maps:get(name, Options)),
    ?assertMatch({mnesia, #{table := diagnostic_sessions}}, maps:get(store, Options)).

assert_contains(Message, Pieces) ->
    [?assertNotEqual(nomatch, binary:match(Message, unicode:characters_to_binary(Piece))) || Piece <- Pieces].
