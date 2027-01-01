-module(zev_postgres_options_tests).
-include_lib("eunit/include/eunit.hrl").

options_test() ->
    Conn = #{host => "localhost", database => "db", username => "user", password => ~"private"},
    Config = #{connection => Conn, schema => ~"app"},
    Bad = fun(Key, Reason, Value) ->
        ?assertEqual({error, {invalid_option, postgres, Key, Reason}}, zev_postgres:open(Value))
    end,
    Bad(options, expected_map, ~"private"),
    Bad(schema, required, #{}),
    Bad(connection, expected_host_username_database, #{schema => ~"app"}),
    Bad(statment_timeout_ms, unknown_key, Config#{statment_timeout_ms => ~"private"}),
    Bad(options, expected_atom_keys, Config#{~"private" => ~"private"}),
    lists:foreach(fun(Name) ->
        ?assertEqual({error, invalid_schema}, zev_postgres:open(Config#{schema := Name}))
    end, [foo, ~"pg_internal", ~"x\n", ~"Mixed", <<>>, binary:copy(~"a", 64)]),
    lists:foreach(fun(N) ->
        Bad(statement_timeout_ms, expected_milliseconds, Config#{statement_timeout_ms => N})
    end, [0, -1, 0.5, 2147483648]),
    Bad(ssl, required, Config),
    Bad(ssl, required, {temporary, Conn#{ssl => true}}),
    Bad(ssl, required, Config#{connection := Conn#{ssl => false}}),
    lists:foreach(fun(Opts) ->
        Bad(ssl_opts, verify_peer_required, Config#{connection :=
            Conn#{ssl => required, ssl_opts => Opts}})
    end, [[], [{verify, verify_none}], [{verify, verify_peer}, {verify, verify_none}]]).
