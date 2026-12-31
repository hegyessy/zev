-module(zev_pg_test).
-moduledoc false.
-compile(warn_missing_doc).
-export([enabled/0, connection/0, with_schema/1, options/1]).

-doc false.
enabled() -> os:getenv("ZEV_TEST_PG_SOCKET") =/= false.

-doc false.
options(Schema) -> #{connection => connection(), schema => Schema}.

-doc false.
connection() ->
    %% A private socket keeps the test cluster off the network. epgsql 4.8
    %% passes this OTP address through to gen_tcp, though its host type omits it.
    Socket = os:getenv("ZEV_TEST_PG_SOCKET"),
    #{host => {local, Socket}, port => 0, tcp_opts => [local],
      database => "postgres", username => "postgres", codecs => []}.

-doc false.
with_schema(Fun) ->
    Schema = <<"test_", (binary:encode_hex(crypto:strong_rand_bytes(12), lowercase))/binary>>,
    #{connection := Config} = Opts = options(Schema),
    {ok, C} = epgsql:connect(Config),
    try
        {ok, [], []} = epgsql:squery(C, ["CREATE SCHEMA ", Schema]),
        try Fun(Opts)
        after
            {ok, [], []} = epgsql:squery(C, ["DROP SCHEMA ", Schema, " CASCADE"])
        end
    after epgsql:close(C) end.
