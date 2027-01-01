%% Both the operator fixture and the application use the same TLS policy.
%% The fault test may proxy the TCP port. The server identity stays localhost.
board_connection(Port) ->
    CA = case os:getenv("BOARD_TEST_PG_CA") of
        false -> error(missing_board_test_pg_ca);
        "" -> error(missing_board_test_pg_ca);
        Path -> filename:absname(Path)
    end,
    #{host => "127.0.0.1", port => list_to_integer(Port),
      username => "postgres", password => os:getenv("BOARD_TEST_PG_PASSWORD"),
      database => "postgres", ssl => required,
      ssl_opts => [{verify, verify_peer}, {server_name_indication, "localhost"}, {cacertfile, CA}]}.
