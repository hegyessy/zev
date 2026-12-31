-module(zev_supabase_context_tests).
-include_lib("eunit/include/eunit.hrl").
-define(USER, ~"123e4567-e89b-12d3-a456-426614174000").
-define(OTHER, ~"123e4567-e89b-12d3-a456-426614174001").

bearer_identity_and_scoped_request_test() ->
    Parent = self(),
    Handler = fun(Request) ->
        case Request of
            <<"GET /auth/v1/user ", _/binary>> ->
                Parent ! {verified, Request},
                zev_supabase_test_tls:reply(200,
                    #{~"id" => ?USER, ~"user_metadata" => #{~"secret" => ~"private-metadata"}});
            <<"PATCH /rest/v1/todos?", _/binary>> ->
                Parent ! {data, Request}, zev_supabase_test_tls:reply(200, [])
        end
    end,
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        ?assertEqual(publishable, zev_supabase:key_type(Client)),
        {ok, Context} = zev_supabase_context:bearer(Client, ~"verified-user.jwt"),
        receive {verified, Verification} ->
            ?assertNotEqual(nomatch, binary:match(Verification, ~"Bearer verified-user.jwt"))
        after 1000 -> error(missing_verification) end,
        ?assertEqual(?USER, zev_supabase_context:user_id(Context)),
        ?assertEqual(?USER, zev_supabase_context:owner_id(Context)),
        redacted(Context, [~"verified-user.jwt", ~"sb_publishable_test", ~"private-metadata"]),
        ?assertEqual({ok, 200, []}, zev_supabase_context:request(Context, patch, ~"/rest/v1/todos",
            [{~"id", ~"eq.a&b"}], #{~"title" => ~"Edited"})),
        receive {data, Request} ->
            ?assertNotEqual(nomatch, binary:match(Request, ~"id=eq.a%26b")),
            ?assertNotEqual(nomatch, binary:match(Request, ~"apikey: sb_publishable_test\r\n")),
            ?assertNotEqual(nomatch, binary:match(Request, ~"Authorization: Bearer verified-user.jwt\r\n")),
            ?assertNotEqual(nomatch, binary:match(Request, ~"Prefer: return=representation\r\n")),
            ?assertNotEqual(nomatch, binary:match(Request, ~B/"title":"Edited"/))
        after 1000 -> error(missing_data_request) end
    end).

concurrent_bearer_identity_isolation_test() ->
    Handler = fun(Request) ->
        {match, [Token]} = re:run(Request, ~S/Authorization: Bearer ([^\r]+)/,
            [{capture, [1], binary}]),
        case Request of
            <<"GET /auth/v1/user ", _/binary>> ->
                Id = case Token of ~"alice.jwt" -> ?USER; ~"bob.jwt" -> ?OTHER end,
                zev_supabase_test_tls:reply(200, #{~"id" => Id});
            <<"GET /rest/v1/todos ", _/binary>> ->
                zev_supabase_test_tls:reply(200, #{~"token" => Token})
        end
    end,
    zev_supabase_test_tls:with_server(Handler, fun(Client) ->
        Parent = self(), Pairs = [{?USER, ~"alice.jwt"}, {?OTHER, ~"bob.jwt"}],
        lists:foreach(fun({Id, Token}) -> spawn(fun() ->
            {ok, Context} = zev_supabase_context:bearer(Client, Token),
            Parent ! {scoped, Id, zev_supabase_context:user_id(Context),
                zev_supabase_context:request(Context, get, ~"/rest/v1/todos", [], undefined)}
        end) end, Pairs),
        lists:foreach(fun({Id, Token}) ->
            receive {scoped, Id, ActualId, Result} ->
                ?assertEqual(Id, ActualId),
                ?assertEqual({ok, 200, #{~"token" => Token}}, Result)
            after 2000 -> error(missing_scoped_result) end
        end, Pairs)
    end).

bearer_failures_test() ->
    lists:foreach(fun({Status, Body, Expected}) ->
        zev_supabase_test_tls:with_server(fun(_) -> zev_supabase_test_tls:reply(Status, Body) end,
            fun(Client) ->
                ?assertEqual({error, Expected}, zev_supabase_context:bearer(Client, ~"bad.jwt"))
            end)
    end, [{401, #{~"message" => ~"bad.jwt private detail"}, unauthorized},
          {503, #{}, unavailable}, {200, #{~"id" => ~"not-a-user"}, invalid_response},
          {200, #{~"id" => <<?USER/binary, $\n>>}, invalid_response}]),
    Client = zev_supabase:new(#{url => ~"https://invalid.test", key => ~"sb_publishable_test"}),
    lists:foreach(fun(Token) ->
        ?assertEqual({error, unauthorized}, zev_supabase_context:bearer(Client, Token))
    end, [undefined, <<>>, ~"bad\r\nInjected: yes"]).

trusted_constructor_and_local_scope_test() ->
    zev_supabase_test_tls:with_server(fun(Request) ->
        %% verified/3 must not make another Auth request.
        ?assertMatch(<<"GET /rest/v1/todos ", _/binary>>, Request),
        zev_supabase_test_tls:reply(200, [])
    end, fun(Client) ->
        Context = zev_supabase_context:verified(Client, ?USER, ~"trusted.jwt"),
        redacted(Context, [~"trusted.jwt", ~"sb_publishable_test"]),
        ?assertEqual({ok, 200, []}, zev_supabase_context:request(Context, get,
            ~"/rest/v1/todos", [], undefined)),
        ?assertError(invalid_supabase_context, zev_supabase_context:local(Client, ~"alice"))
    end),
    Parent = self(),
    zev_supabase_test_tls:with_server(fun(Request) ->
        Parent ! {local_request, Request}, zev_supabase_test_tls:reply(200, [])
    end, #{key => ~"sb_secret_test"}, fun(Client) ->
        ?assertEqual(secret, zev_supabase:key_type(Client)),
        Context = zev_supabase_context:local(Client, ~"alice"),
        ?assertEqual(~"alice", zev_supabase_context:user_id(Context)),
        ?assertEqual(~"local:alice", zev_supabase_context:owner_id(Context)),
        redacted(Context, [~"sb_secret_test"]),
        ?assertEqual({ok, 200, []}, zev_supabase_context:request(Context, get, ~"/rest/v1/todos",
            [{~"owner_id", <<"eq.", (zev_supabase_context:owner_id(Context))/binary>>}], undefined)),
        receive {local_request, Request} ->
            ?assertNotEqual(nomatch, binary:match(Request, ~"owner_id=eq.local%3Aalice")),
            ?assertNotEqual(nomatch, binary:match(Request, ~"apikey: sb_secret_test\r\n")),
            ?assertEqual(nomatch, binary:match(Request, ~"Authorization:"))
        after 1000 -> error(missing_local_request) end,
        ?assertError(invalid_supabase_context, zev_supabase_context:verified(Client, ?USER, ~"private.jwt")),
        ?assertError(invalid_supabase_context, zev_supabase_context:bearer(Client, ~"private.jwt"))
    end).

invalid_context_diagnostics_test() ->
    Client = zev_supabase:new(#{url => ~"https://invalid.test", key => ~"sb_publishable_private"}),
    lists:foreach(fun({Id, Token}) ->
        try zev_supabase_context:verified(Client, Id, Token) of
            _ -> error(accepted_invalid_context)
        catch error:invalid_supabase_context:Stack ->
            redacted(Stack, [~"sb_publishable_private", ~"private.jwt"])
        end
    end, [{~"not-a-user", ~"private.jwt"}, {?USER, <<>>}, {?USER, ~"private.jwt\n"}]),
    ?assertError(invalid_supabase_context, zev_supabase_context:local(#{}, ~"alice")),
    ?assertError(invalid_supabase_context, zev_supabase_context:user_id(#{})),
    ?assertError(invalid_supabase_context, zev_supabase_context:owner_id(#{})),
    ?assertError(invalid_supabase_context, zev_supabase_context:request(#{}, get, ~"/rest/v1/todos", [], undefined)),
    ?assertError({invalid_supabase_config, configuration}, zev_supabase:key_type(#{})).

redacted(Term, Secrets) ->
    Formatted = iolist_to_binary(io_lib:format("~p", [Term])),
    lists:foreach(fun(Secret) -> ?assertEqual(nomatch, binary:match(Formatted, Secret)) end, Secrets).
