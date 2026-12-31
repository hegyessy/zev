-module(zev_supabase_context).
-moduledoc """
Verified identity and request-local Supabase access.

`bearer/2` verifies through Auth; `zev_supabase_sessions:context/2` uses an existing
login and the authority's refresh lifecycle. Read identity with `user_id/1`, then
call `request/5`. A closure prevents ordinary token printing; keep contexts on
the server, outside browser sessions.

`local/2` trusts application-verified users and uses a secret client; repositories
must filter every read/mutation by its `local:`-prefixed `owner_id/1` because
secret keys bypass RLS. `verified/3` trusts an already verified UUID/token pair;
shape checks make no Auth request. Never construct it from unverified request
or cookie values.
""".
-compile(warn_missing_doc).
-export([bearer/2, local/2, verified/3, user_id/1, owner_id/1, request/5]).
-export_type([context/0]).
-doc "Opaque request-local identity/access; keep server-side, outside browser sessions.".
-opaque context() :: {?MODULE, binary(), binary(), fun((term(), term(), term(), term()) -> term())}.

-doc """
Verifies `Token` with Auth; returns `{ok, Context}` for its UUID.

Requires a publishable client; wrong kind raises `invalid_supabase_context`.
Invalid tokens return `{error, unauthorized}`; provider/response failures return
`{error, unavailable | invalid_response}`. Retains the token for this request
without refreshing it.
""".
-spec bearer(zev_supabase:client(), binary()) ->
    {ok, context()} | {error, unauthorized | unavailable | invalid_response}.
bearer(Client, Token) ->
    require_key(Client, publishable),
    case valid_token(Token) of
        false -> {error, unauthorized};
        true ->
            case zev_supabase_auth:user(Client, Token) of
                {ok, UserId} ->
                    try {ok, verified(Client, UserId, Token)}
                    catch error:invalid_supabase_context -> {error, invalid_response} end;
                Error -> Error
            end
    end.

-doc """
Trusts an application-verified nonempty binary user ID and secret client.

Returns a context with owner `local:` followed by `UserId`; performs no
authentication. Secret access bypasses RLS: filter reads and mutations by
`owner_id/1`. Invalid arguments raise `invalid_supabase_context`.
""".
-spec local(zev_supabase:client(), binary()) -> context().
local(Client, UserId) ->
    require_key(Client, secret),
    require(is_binary(UserId) andalso byte_size(UserId) > 0),
    context(Client, UserId, <<"local:", UserId/binary>>, server).

-doc """
Trusts an already verified UUID/token pair without contacting Auth.

Requires a publishable client, UUID binary and nonempty printable ASCII token.
The caller must verify that token and ID belong together; shape checks do not
authenticate them. Invalid inputs raise `invalid_supabase_context`.
""".
-spec verified(zev_supabase:client(), binary(), binary()) -> context().
verified(Client, UserId, Token) ->
    require_key(Client, publishable),
    require(valid_user(UserId) andalso valid_token(Token)),
    context(Client, UserId, UserId, {user, Token}).

context(Client, UserId, OwnerId, Auth) ->
    {?MODULE, UserId, OwnerId, fun(Method, Path, Query, Body) ->
        zev_supabase:request(Client, Method, Path, Query, Auth, Body)
    end}.

-doc "Returns the verified or application-supplied user ID; invalid contexts raise `invalid_supabase_context`.".
-spec user_id(context()) -> binary().
user_id({?MODULE, UserId, _, Request}) when is_function(Request, 4) -> UserId;
user_id(_) -> invalid().

-doc "Returns the provider UUID or the prefixed local owner ID for repository filtering; invalid contexts raise `invalid_supabase_context`.".
-spec owner_id(context()) -> binary().
owner_id({?MODULE, _, OwnerId, Request}) when is_function(Request, 4) -> OwnerId;
owner_id(_) -> invalid().

-doc """
Calls `zev_supabase:request/6` with this context's credential and its method,
path, query, body and result conventions.

Provider contexts use the verified bearer token; local contexts use the server
secret. Inserts no owner filter. Invalid contexts raise `invalid_supabase_context`.
""".
-spec request(context(), get | post | patch | put | delete, binary(),
    [{binary(), binary()}], term()) ->
    {ok, integer(), term()} | {error, unavailable | invalid_response | response_too_large}.
request({?MODULE, _, _, Request}, Method, Path, Query, Body) when is_function(Request, 4) ->
    Request(Method, Path, Query, Body);
request(_, _, _, _, _) -> invalid().

require_key(Client, Kind) ->
    try require(zev_supabase:key_type(Client) =:= Kind)
    catch _:_ -> invalid() end.
require(true) -> ok;
require(false) -> invalid().
invalid() -> error(invalid_supabase_context, []).

valid_user(UserId) when is_binary(UserId) ->
    re:run(UserId, ~S/^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/,
        [{capture, none}]) =:= match;
valid_user(_) -> false.
valid_token(Token) when is_binary(Token), byte_size(Token) > 0 ->
    lists:all(fun(C) -> C > 32 andalso C < 127 end, binary_to_list(Token));
valid_token(_) -> false.
