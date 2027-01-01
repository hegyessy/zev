-module(zev_supabase_auth).
-moduledoc """
Stateless Supabase password authentication and server-side PKCE email flows.

Use a publishable client. `sign_up/5` and `recover/4` send provider-default links;
`exchange_code/3` returns tokens requiring `user/2` verification before access.
Keep random 43..128-character PKCE verifiers on the server. Redirects must be
fixed configuration, never form input. Signup requires email confirmation.

Validate application input rules before Auth. Signup/recovery errors omit
provider diagnostics; public signup must present identical success/rejection
messages. `zev_supabase_sessions` owns browser flow authorization, one-time
recovery consumption and token rotation.
""".
-compile(warn_missing_doc).
-export([sign_in/3, refresh/2, user/2, sign_out/2,
         sign_up/5, recover/4, exchange_code/3, update_password/3]).

-doc """
Requests a PKCE confirmation email with a publishable client; creates no login.

`Email`/`Password`: nonempty binaries, at most 320/4096 bytes. `Redirect`: fixed
absolute HTTP(S) URL with a path, no credentials/query/fragment, at most 2048
bytes; configure it in the provider's allowed redirects. `Challenge`: 43-character
base64url SHA-256 digest of a server-held random verifier. Enable email confirmation.

Returns `ok` for acknowledgement, `{error, rejected}` for invalid input/provider
rejection, otherwise `{error, unavailable}`. Public pages must present identical
messages for `ok` and `rejected` to avoid disclosing accounts.
""".
-spec sign_up(zev_supabase:client(), binary(), binary(), binary(), binary()) ->
    ok | {error, rejected | unavailable}.
sign_up(Client, Email, Password, Redirect, Challenge) ->
    case text(Email, 320) andalso text(Password, 4096) andalso
            redirect(Redirect) andalso pkce(Challenge, 43, 43) of
        true -> signup_result(zev_supabase:request(Client, post, ~"/auth/v1/signup",
            [{~"redirect_to", Redirect}], anonymous,
            #{~"email" => Email, ~"password" => Password,
              ~"code_challenge" => Challenge, ~"code_challenge_method" => ~"s256"}));
        false -> {error, rejected}
    end.

-doc """
Requests a recovery email with the publishable client, fixed redirect and PKCE
challenge requirements of `sign_up/5`.

Returns `ok`, `{error, rejected}` or `{error, unavailable}`; creates no login or
recovery authorization. Retain the verifier server-side for `exchange_code/3`.
Present identical accepted/rejected messages publicly.
""".
-spec recover(zev_supabase:client(), binary(), binary(), binary()) ->
    ok | {error, rejected | unavailable}.
recover(Client, Email, Redirect, Challenge) ->
    case text(Email, 320) andalso redirect(Redirect) andalso pkce(Challenge, 43, 43) of
        true -> account_result(zev_supabase:request(Client, post, ~"/auth/v1/recover",
            [{~"redirect_to", Redirect}], anonymous,
            #{~"email" => Email, ~"code_challenge" => Challenge,
              ~"code_challenge_method" => ~"s256"}));
        false -> {error, rejected}
    end.

-doc """
Exchanges a provider code with its server-held PKCE verifier.

`Code`: nonempty binary, at most 4096 bytes. `Verifier`: 43..128 ASCII letters,
digits, `.`, `_`, `~` or `-`. Returns `{ok, Tokens}` with binary keys
`access_token`, `refresh_token`, `expires_at` (Unix seconds). Verify with `user/2`
before granting access. The provider consumes codes once; uncertain network
results are unsafe to retry automatically.

Returns `{error, unauthorized}` for invalid input/denial, `{error, unavailable}`
for transport failure, `{error, invalid_response}` for malformed replies.
""".
-spec exchange_code(zev_supabase:client(), binary(), binary()) ->
    {ok, map()} | {error, unauthorized | unavailable | invalid_response}.
exchange_code(Client, Code, Verifier) ->
    case text(Code, 4096) andalso pkce(Verifier, 43, 128) of
        true -> tokens(zev_supabase:request(Client, post, ~"/auth/v1/token",
            [{~"grant_type", ~"pkce"}], anonymous,
            #{~"auth_code" => Code, ~"code_verifier" => Verifier}));
        false -> {error, unauthorized}
    end.

-doc """
Updates a password using a publishable client and access token.

`Password`/token: nonempty binaries, at most 4096/16384 bytes. Returns `ok` or
`{error, rejected | unauthorized | unavailable}`. Browser recovery authorization,
local-handle consumption and application-session revocation require
`zev_supabase_sessions:reset_password/3`; this function performs none of them.
""".
-spec update_password(zev_supabase:client(), binary(), binary()) ->
    ok | {error, rejected | unauthorized | unavailable}.
update_password(Client, AccessToken, Password) ->
    case text(AccessToken, 16384) andalso text(Password, 4096) of
        false -> {error, rejected};
        true -> case zev_supabase:request(Client, put, ~"/auth/v1/user", [],
                {user, AccessToken}, #{~"password" => Password}) of
            {ok, Status, #{~"id" := ID}} when Status >= 200, Status < 300 ->
                case user_id(ID) of true -> ok; false -> {error, unavailable} end;
            {ok, Status, _} when Status >= 200, Status < 300 -> {error, unavailable};
            {ok, Status, _} when Status =:= 401; Status =:= 403 -> {error, unauthorized};
            Result -> account_result(Result)
        end
    end.

%% PKCE signup requires confirmation, so a token response is not an acknowledgement.
signup_result({ok, Status, #{~"id" := ID}}) when Status >= 200, Status < 300 ->
    case user_id(ID) of true -> ok; false -> {error, unavailable} end;
signup_result({ok, Status, _}) when Status >= 200, Status < 300 -> {error, unavailable};
signup_result(Result) -> account_result(Result).

%% User responses include editable metadata; never use it to infer privileges.
account_result({ok, Status, Body}) when Status >= 200, Status < 300, is_map(Body) -> ok;
account_result({ok, Status, _}) when Status =:= 400; Status =:= 401;
                                       Status =:= 403; Status =:= 422 -> {error, rejected};
account_result(_) -> {error, unavailable}.

text(Value, Max) ->
    is_binary(Value) andalso byte_size(Value) > 0 andalso byte_size(Value) =< Max
        andalso unicode:characters_to_binary(Value) =:= Value.
pkce(Value, Min, Max) ->
    text(Value, Max) andalso byte_size(Value) >= Min andalso
        re:run(Value, ~S/^[A-Za-z0-9._~-]+\z/, [{capture, none}]) =:= match.
redirect(Value) ->
    try
        true = text(Value, 2048),
        #{scheme := Scheme, host := Host, path := <<"/", _/binary>>} = Parts = uri_string:parse(Value),
        true = byte_size(Host) > 0,
        true = lists:member(Scheme, [~"https", ~"http"]),
        true = map_size(maps:without([scheme, host, port, path], Parts)) =:= 0,
        true = lists:all(fun(C) -> C > 32 andalso C < 127 end, binary_to_list(Value)),
        true
    catch _:_ -> false end.

user_id(ID) when is_binary(ID) ->
    re:run(ID, ~S/^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/,
        [{capture, none}]) =:= match;
user_id(_) -> false.

-doc """
Signs in with a publishable client and nonempty UTF-8 email and password
(up to 320 and 4096 bytes respectively). Invalid inputs return
`{error, unauthorized}` before contacting the provider.

Returns `{ok, Tokens}` with binary keys `access_token`, `refresh_token`,
`expires_at` (future Unix seconds). Verify identity with `user/2` before access.
Errors are `{error, unauthorized | unavailable | invalid_response}` for denied
credentials, provider/transport failure or malformed replies respectively.
""".
sign_in(Client, Email, Password) ->
    case text(Email, 320) andalso text(Password, 4096) of
        true -> tokens(zev_supabase:request(Client, post, ~"/auth/v1/token",
            [{~"grant_type", ~"password"}], anonymous,
            #{~"email" => Email, ~"password" => Password}));
        false -> {error, unauthorized}
    end.

-doc """
Exchanges a nonempty binary refresh token for the token/result shapes of `sign_in/3`.

Use replacement credentials together. Serialize refreshes for each login; this
function provides no coordination. `zev_supabase_sessions` owns browser rotation.
Errors: `{error, unauthorized | unavailable | invalid_response}`.
""".
refresh(Client, RefreshToken) when is_binary(RefreshToken), byte_size(RefreshToken) > 0 ->
    tokens(zev_supabase:request(Client, post, ~"/auth/v1/token",
        [{~"grant_type", ~"refresh_token"}], anonymous, #{~"refresh_token" => RefreshToken}));
refresh(_, _) -> {error, unauthorized}.

-doc """
Checks a bearer token with Auth using a publishable client; returns `{ok, UserUUID}`
or `{error, unauthorized | unavailable | invalid_response}`.

Returns only the UUID, never privileges inferred from editable metadata. Checks
the Auth user endpoint, not `auth.sessions`; grants no row ownership.
""".
user(Client, AccessToken) ->
    case zev_supabase:request(Client, get, ~"/auth/v1/user", [], {user, AccessToken}, undefined) of
        {ok, Status, #{~"id" := ID}} when Status >= 200, Status < 300, is_binary(ID) ->
            case user_id(ID) of
                true -> {ok, ID};
                false -> {error, invalid_response}
            end;
        Result -> failure(Result)
    end.

-doc """
Requests `scope=local` provider logout using a publishable client and bearer token.

Returns `ok` or `{error, unauthorized | unavailable | invalid_response}`.
Browser sessions and local handles remain; retire them with
`zev_supabase_sessions:revoke/2` or `zev_supabase_sessions:logout/2`.
Issued access tokens may remain usable until expiry.
""".
sign_out(Client, AccessToken) ->
    case zev_supabase:request(Client, post, ~"/auth/v1/logout", [{~"scope", ~"local"}],
                             {user, AccessToken}, undefined) of
        {ok, Status, _} when Status >= 200, Status < 300 -> ok;
        Result -> failure(Result)
    end.

tokens({ok, Status, #{~"access_token" := Access, ~"refresh_token" := Refresh} = Body})
        when Status >= 200, Status < 300, is_binary(Access), byte_size(Access) > 0,
             is_binary(Refresh), byte_size(Refresh) > 0 ->
    Expiry = case maps:get(~"expires_at", Body, undefined) of
        undefined -> case maps:get(~"expires_in", Body, undefined) of
            N when is_integer(N), N > 0 -> erlang:system_time(second) + N;
            _ -> invalid
        end;
        Value -> Value
    end,
    case is_integer(Expiry) andalso Expiry > erlang:system_time(second) of
        true -> {ok, #{~"access_token" => Access, ~"refresh_token" => Refresh, ~"expires_at" => Expiry}};
        false -> {error, invalid_response}
    end;
tokens(Result) -> failure(Result).

failure({ok, Status, _}) when Status =:= 400; Status =:= 401; Status =:= 403; Status =:= 422 ->
    {error, unauthorized};
failure({ok, Status, _}) when Status >= 500; Status =:= 429 -> {error, unavailable};
failure({error, invalid_request}) -> {error, unauthorized};
failure({error, unavailable}) -> {error, unavailable};
failure(_) -> {error, invalid_response}.
