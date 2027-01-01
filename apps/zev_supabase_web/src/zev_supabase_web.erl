-module(zev_supabase_web).
-moduledoc """
Optional Supabase integration for Zev browser sessions and bearer API routes.

Build reusable settings with `new/1` or `from_env/1`; supervise `children/1`.
Provider mode uses a publishable client and named single-node token authority;
local mode uses a secret client and application verifier. Memory is default;
`authority_options` selects durable provider storage. Connections/contexts avoid
ordinary credential printing but provide neither encryption nor a trust boundary.

Attach `middleware/1` before authentication handlers. Browser routes must run
`zev:browser()` for sessions and CSRF/origin checks. Protect with `require/0`;
renew `sign_in/3` data with `zev_session:renew/2`. Logout uses `sign_out/2` without
requiring a login. The app owns routes, forms, messages and success redirects.
Bearer routes use `require(#{auth => bearer})` without sessions or cookie fallback.
Build a single connection at startup and reuse it across routes. Each token
check opens a TLS connection and counts against the provider's request quota.
Set an upstream request rate limit too. A concurrency cap alone cannot limit
the number of fast requests per second.
Protection assigns `user_id` and a `supabase` context, marking responses no-store;
browser middleware also prevents caching login/logout responses.

Provider account flows require a fixed same-origin `callback_url`: renew pending
data from `sign_up/3`/`recover/2`, then tagged data from `confirm/2`; redirect
immediately to a fixed clean URL. Recovery grants no private-page access.
After `reset_password/2` succeeds, clear the session and require fresh login. Email links
must return to the initiating browser; pending/recovery flows have bounded
lifetimes and disappear on authority restart. Never render codes, verifiers or
tokens. Present identical signup
success/rejection messages. Apply `account_response/1` to all account responses,
including errors; its referrer policies protect callback codes and retain form
origins for CSRF checks.

See `from_env/1` for durable browser/token storage settings. Startup explicitly
calls `start_storage/1`; configure browser sessions with `browser_store/1` and
run repeatable `install_storage/1` as operator setup. Startup never creates tables.
Package/load optional Mnesia without starting it before directory configuration;
local account storage and durable sessions must share one directory per node.
""".
-compile(warn_missing_doc).
-export([new/1, from_env/1, children/1, middleware/1, require/0, require/1,
         sign_in/3, sign_out/2, sign_up/3, recover/2, confirm/2,
         reset_password/2, account_response/1, browser_store/1,
         start_storage/1, install_storage/1]).
-export_type([connection/0]).
-doc "Opaque reusable server-side integration settings.".
-opaque connection() :: {zev_supabase_web, fun(() -> map())}.

-doc """
Builds settings without starting processes or contacting the provider.

Provider mode: required publishable `client` and `authority` (local atom or
`{via, Module, Name}`); optional `authority_options` passed to
`zev_supabase_sessions`, excluding `client`/`name`. The positive
`max_bearer_checks` setting (default 32) limits simultaneous bearer checks
per connection. Excess requests receive 503 without waiting. Account flows also require
`callback_url`: fixed absolute HTTPS URL (HTTP only on loopback), with path,
without credentials/query/fragment, matching the browser origin. A scheme's
default port may be written or left out on either.

Local mode accepts exactly secret `client` and `verify`, a username/password
function returning `{ok, NonemptyBinaryUserId}`, `error` or `{error, unavailable}`.
Repositories must filter secret-key operations by owner. Invalid/unknown settings
raise `{invalid_option, supabase_web, Key, Reason}` without supplied values.
For example, `verify` requires `{expected_function, 2}` and `callback_url`
requires `expected_callback_url`. Nested authority settings are checked by
`children/1` with the `supabase_sessions` scope.
""".
-spec new(map()) -> connection().
new(Options) ->
    allowed_options(Options, [client, authority, authority_options, callback_url, verify, max_bearer_checks]),
    Client = zev_options:required(Options, client, supabase_web),
    Config = case {maps:is_key(authority, Options), maps:is_key(verify, Options)} of
        {true, true} ->
            zev_options:require(false, supabase_web, authority, conflicts_with_verify);
        {true, false} ->
            Authority = maps:get(authority, Options),
            zev_options:require(authority(Authority), supabase_web, authority, expected_authority),
            client_type(Client, publishable),
            AuthorityOptions = maps:get(authority_options, Options, #{}),
            zev_options:require(is_map(AuthorityOptions), supabase_web, authority_options, expected_map),
            zev_options:require(not maps:is_key(client, AuthorityOptions) andalso
                not maps:is_key(name, AuthorityOptions), supabase_web, authority_options, reserved_keys),
            case maps:find(callback_url, Options) of
                {ok, Callback} -> _ = callback_origin(Callback);
                error -> ok
            end,
            Limit = maps:get(max_bearer_checks, Options, 32),
            zev_options:require(is_integer(Limit) andalso Limit > 0,
                supabase_web, max_bearer_checks, expected_positive_integer),
            Options#{mode => supabase, bearer_budget => {atomics:new(1, []), Limit}};
        {false, true} ->
            [zev_options:require(not maps:is_key(Key, Options), supabase_web, Key, requires_authority)
                || Key <- [authority_options, callback_url, max_bearer_checks]],
            Verify = maps:get(verify, Options),
            zev_options:require(is_function(Verify, 2), supabase_web, verify, {expected_function, 2}),
            client_type(Client, secret),
            Options#{mode => local};
        {false, false} ->
            zev_options:require(false, supabase_web, authority, required)
    end,
    {zev_supabase_web, fun() -> Config end}.

%% Do not include unknown keys: arbitrary map keys can themselves hold secrets.
allowed_options(Options, Keys) ->
    zev_options:require(is_map(Options), supabase_web, options, expected_map),
    zev_options:require(map_size(maps:without(Keys, Options)) =:= 0,
        supabase_web, options, unknown_keys).

client_type(Client, Expected) ->
    Actual = try zev_supabase:key_type(Client)
        catch error:{invalid_supabase_config, configuration} ->
            zev_options:require(false, supabase_web, client, expected_client)
        end,
    Reason = case Expected of publishable -> expected_publishable_client; secret -> expected_secret_client end,
    zev_options:require(Actual =:= Expected, supabase_web, client, Reason).

authority(Name) when is_atom(Name) -> true;
authority({via, Module, _}) when is_atom(Module) -> true;
authority(_) -> false.

%% File reading remains explicit in the application. Host values take precedence.
-doc """
Builds settings from host environment with optional fallback `env` map.

Reads `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` (provider) or
`SUPABASE_SECRET_KEY` (local `verify`); prefixes must match. Accepts `new/1`'s
`authority`, `authority_options`, `verify`, `callback_url`, plus trusted
`session_table` atom for durable browser sessions. Load dotenv explicitly and
pass parsed values in `env`.

`SESSION_STORE`: `memory` (default) or `mnesia`, requiring `SESSION_DATA_DIR` and
`session_table`. Durable provider mode additionally needs a distinct local atom
authority and exactly one of `SUPABASE_TOKEN_KEY`/`SUPABASE_TOKEN_KEY_FILE`:
standard base64 for 32 random bytes. Files are bounded and may end in a newline.
Host values override fallbacks separately for each name; empty values are absent.
Protect/preserve the key separately from storage to reopen sessions.

Invalid integration options use `new/1`'s `invalid_option` contract; invalid
`env` raises `{invalid_option, supabase_web, env, expected_map}`. Invalid
environment raises `{invalid_environment, Name, Reason}`; client URL/key
validation uses the `supabase` scope. Configuration
starts no Mnesia; call `start_storage/1` at startup and `install_storage/1`
explicitly before first use.
""".
-spec from_env(map()) -> connection().
from_env(Options) when is_map(Options) ->
    allowed_options(Options, [env, session_table, verify, authority, authority_options, callback_url, max_bearer_checks]),
    Env = maps:get(env, Options, #{}),
    zev_options:require(is_map(Env), supabase_web, env, expected_map),
    Base = maps:without([env, session_table], Options),
    KeyName = case Base of
        #{verify := _} -> "SUPABASE_SECRET_KEY";
        _ -> "SUPABASE_PUBLISHABLE_KEY"
    end,
    Key = zev_env:reveal(zev_env:secret(KeyName, Env)),
    Expected = case maps:is_key(verify, Base) of true -> secret; false -> publishable end,
    case {Expected, Key} of
        {publishable, <<"sb_publishable_", _/binary>>} -> ok;
        {secret, <<"sb_secret_", _/binary>>} -> ok;
        _ -> error({invalid_environment, list_to_binary(KeyName), wrong_key_type}, [])
    end,
    Client = zev_supabase:new(#{url => zev_env:required("SUPABASE_URL", Env), key => Key}),
    Connection = new(Base#{client => Client}),
    Settings = zev_supabase_web_storage:from_env(config(Connection),
        maps:get(session_table, Options, undefined), Env),
    {zev_supabase_web, fun() -> Settings end};
from_env(_) -> zev_options:require(false, supabase_web, options, expected_map).

-doc """
Returns configured browser-store and provider-authority child specifications.

Supervise after `start_storage/1`. Provider mode includes named
`zev_supabase_sessions`; local mode has no authority child. Only durable browser
storage adds a store child. Invalid nested authority settings raise
`{invalid_option, supabase_sessions, Key, Reason}`; nested store keys use
`{store, table}`, `{store, key}`, or `{store, options}`. Installs no tables.
""".
-spec children(connection()) -> [map()].
children(Connection) ->
    Settings = config(Connection),
    zev_supabase_web_storage:children(Settings) ++ case Settings of
        #{mode := supabase, client := Client, authority := Authority} = Settings ->
            AuthorityOptions = maps:get(authority_options, Settings, #{}),
            [zev_supabase_sessions:child_spec(AuthorityOptions#{client => Client, name => Authority})];
        #{mode := local} -> []
    end.

%% Mnesia is optional and starts only through this explicit application call.
-doc "Returns `memory` or `{zev_session_mnesia, Table}` for the browser session configuration; starts no storage.".
-spec browser_store(connection()) -> memory | {zev_session_mnesia, atom()}.
browser_store(Connection) -> zev_supabase_web_storage:browser_store(config(Connection)).
-doc """
Selects the persistent directory and starts configured Mnesia; returns `ok`.

`SESSION_DATA_DIR` uses UTF-8. In Latin-1 filename mode Ze'ev preserves the
original UTF-8 bytes as before. Keep the runtime filename mode stable.
In UTF-8 filename mode, before upgrading a non-ASCII path from 0.13,
stop the node, check mounts and back up the entire existing Mnesia directory
and token key separately. Prior releases interpreted each UTF-8 byte as a
character. If that old path exists or cannot be checked, startup fails with
`{supabase_web_storage, directory_conflict}`. With the node stopped, move the
verified database to the intended unused path and update any shared account
settings. If both paths exist, reconcile them offline before proceeding.
Never install over existing data to resolve this error.

Memory is a no-op. Running Mnesia must use the same absolute directory or this
raises `{supabase_web_storage, directory_conflict}`. Other startup failures raise
`{supabase_web_storage, startup_failed}`. Installs no tables. Package optional
Mnesia without starting it before directory selection.
""".
-spec start_storage(connection()) -> ok.
start_storage(Connection) -> zev_supabase_web_storage:start(config(Connection)).
-doc """
Explicitly starts storage and installs browser/provider-token tables; returns `ok`.

Repeatable operator setup before serving. See `start_storage/1` for directory
migration and conflicts. Use ordinary startup's directory/key.
For a durable provider store in `new/1` without browser storage, set
`mnesia.dir` first. Installation creates only the provider table. Memory
is a no-op. Storage/installer errors propagate. `start_storage/1` never
installs tables.
""".
-spec install_storage(connection()) -> ok.
install_storage(Connection) -> zev_supabase_web_storage:install(config(Connection)).

-doc """
Attaches `Connection` before protection/account handlers; authenticates nothing
and starts no children.

Duplicate attachment raises `nested_supabase_middleware`; authentication helpers
without attachment raise `supabase_middleware_required`.
""".
-spec middleware(connection()) -> zev_http:middleware().
middleware(Connection) ->
    _ = config(Connection),
    fun(Ctx, Next) ->
        case maps:is_key(zev_supabase, Ctx) of
            true -> error(nested_supabase_middleware);
            false -> Next(Ctx#{zev_supabase => Connection})
        end
    end.

-doc """
Session protection with `/login` denial redirect; equivalent to `require(#{})`.

Run browser session middleware first. Success assigns `user_id` and a `supabase`
data context; see `require/1` for denial/failure behavior.
""".
require() -> require(#{}).
-doc """
Protects routes with `auth => session | bearer` (default `session`) and
`login => Path` (default `/login`, local absolute path excluding `//...`).
Set `errors => json` for JSON 401/503 instead of redirects and text.
Bearer 401s include a Bearer challenge in either format.
Invalid/unknown options raise `{invalid_option, supabase_web, Key, Reason}`.

Session mode requires browser session middleware, reads the authority handle or
verified local ID, redirects denial and clears stale data. Bearer mode accepts
only Authorization headers, never cookies; denial returns 401 and local-account
connections cannot authorize bearer requests. Provider failure returns 503.
Success assigns `user_id` and sets context key `supabase`. All protected responses
carry `cache-control: no-store`.
""".
-spec require(map()) -> zev_http:middleware().
require(Options) ->
    allowed_options(Options, [auth, login, errors]),
    Auth = maps:get(auth, Options, session),
    zev_options:require(lists:member(Auth, [session, bearer]), supabase_web, auth, expected_session_or_bearer),
    Login = maps:get(login, Options, ~"/login"),
    zev_options:require(local_login(Login), supabase_web, login, expected_local_path),
    Format = maps:get(errors, Options, default),
    zev_options:require(lists:member(Format, [default, json]), supabase_web, errors, expected_default_or_json),
    Settings = #{auth => Auth, login => Login, errors => Format},
    fun(Ctx, Next) -> protect(Settings, config(connection(Ctx)), Ctx, Next) end.

local_login(<<"//", _/binary>>) -> false;
local_login(<<"/", _/binary>> = Path) ->
    try zev_http:redirect(Path), true catch _:_ -> false end;
local_login(_) -> false.

protect(#{auth := bearer} = Settings, #{mode := local}, _, _) ->
    no_store(denial(Settings));
protect(#{auth := bearer} = Settings, #{client := Client, bearer_budget := Budget}, Ctx, Next) ->
    case zev_api:bearer(Ctx) of
        {ok, Token} -> authorized(check_bearer(Client, Token, Budget), Ctx, Next,
            fun() -> denial(Settings) end, Settings);
        error -> no_store(denial(Settings))
    end;
protect(#{auth := session} = Settings, Config, Ctx, Next) ->
    Key = session_key(Config),
    Value = zev_session:get(Key, Ctx, undefined),
    Result = case {Value, Config} of
        {undefined, _} -> {error, unauthorized};
        {_, #{mode := supabase, authority := Authority}} -> zev_supabase_sessions:context(Authority, Value);
        {_, #{mode := local, client := Client}} when is_binary(Value), byte_size(Value) > 0 ->
            try {ok, zev_supabase_context:local(Client, Value)}
            catch _:_ -> {error, unauthorized} end;
        _ -> {error, unauthorized}
    end,
    Denied = fun() ->
        Response = denial(Settings),
        case Value of undefined -> Response; _ -> zev_session:clear(Response) end
    end,
    authorized(Result, Ctx, Next, Denied, Settings).

%% The worker owns the slot for the duration of the provider call. An
%% abruptly disconnected request must neither leak nor free its slot early.
check_bearer(Client, Token, {Count, Limit}) ->
    Caller = self(),
    Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        process_flag(sensitive, true),
        Result = try
            case atomics:add_get(Count, 1, 1) =< Limit of
                true -> zev_supabase_context:bearer(Client, Token);
                false -> {error, unavailable}
            end
        catch _:_ -> {error, unavailable}
        after atomics:sub(Count, 1, 1) end,
        Caller ! {Ref, Result}
    end),
    receive
        {Ref, Result} -> erlang:demonitor(Monitor, [flush]), Result;
        {'DOWN', Monitor, process, Pid, _} -> {error, unavailable}
    end.

authorized({ok, Context}, Ctx, Next, _, _) ->
    UserId = zev_supabase_context:user_id(Context),
    no_store(Next((zev_http:assign(user_id, UserId, Ctx))#{supabase => Context}));
authorized({error, Reason}, _, _, _, #{errors := json})
        when Reason =:= unavailable; Reason =:= invalid_response ->
    no_store(zev_api:failure(503, unavailable));
authorized({error, unavailable}, _, _, _, _) ->
    no_store(zev_http:text(503, ~"Sign-in is temporarily unavailable."));
authorized({error, invalid_response}, _, _, _, _) ->
    no_store(zev_http:text(503, ~"Sign-in is temporarily unavailable."));
authorized(_, _, _, Denied, _) -> no_store(Denied()).

denial(#{auth := bearer} = Settings) ->
    Body = case Settings of
        #{errors := json} -> zev_api:failure(401, unauthorized);
        _ -> zev_http:text(401, ~"Sign-in required.")
    end,
    zev_http:header(~"www-authenticate", ~"Bearer", Body);
denial(#{errors := json}) -> zev_api:failure(401, unauthorized);
denial(#{login := Login}) -> zev_http:redirect(Login).

-doc """
Checks credentials: `{ok, SessionData}`, `error` or `{error, unavailable}`.

Requires integration middleware. Provider mode creates an authority handle;
local mode calls `verify`. After browser session/CSRF middleware, save data with
`zev_session:renew/2`. Response changes and login redirects remain caller-owned.
""".
-spec sign_in(binary(), binary(), zev_http:context()) ->
    {ok, map()} | error | {error, unavailable}.
sign_in(Username, Password, Ctx) ->
    Config = config(connection(Ctx)),
    case Config of
        #{mode := supabase, authority := Authority} ->
            case zev_supabase_sessions:establish(Authority, Username, Password) of
                {ok, Handle, _} -> {ok, #{supabase_handle => Handle}};
                {error, unauthorized} -> error;
                _ -> {error, unavailable}
            end;
        #{mode := local, verify := Verify} ->
            try Verify(Username, Password) of
                {ok, UserId} when is_binary(UserId), byte_size(UserId) > 0 ->
                    {ok, #{local_user_id => UserId}};
                error -> error;
                {error, unauthorized} -> error;
                _ -> {error, unavailable}
            catch _:_ -> {error, unavailable} end
    end.

-doc """
Revokes authorization and clears `Response`'s browser session.

Run after browser middleware without requiring login. Provider mode acknowledges
local login/auxiliary-handle revocation before remote logout; local mode clears
browser authorization. Returns `Response` with clear-session effect and no-store,
or a no-store 503 on failure. If the provider authority is unavailable, the
browser session is still revoked locally. A 503 cannot confirm remote logout
or revocation when the browser store itself fails.
A browser with no login, recovery or flow handle needs no authority call.
""".
-spec sign_out(zev_http:context(), zev_session:result()) -> zev_session:result().
sign_out(Ctx, Response) ->
    Result = case config(connection(Ctx)) of
        #{mode := supabase, authority := Authority} ->
            Handle = zev_session:get(supabase_handle, Ctx,
                zev_session:get(supabase_recovery, Ctx,
                    zev_session:get(supabase_flow, Ctx, undefined))),
            case Handle of
                undefined -> ok;
                _ -> zev_supabase_sessions:revoke(Authority, Handle)
            end;
        #{mode := local} -> ok
    end,
    case Result of
        ok -> no_store(zev_session:clear(Response));
        _ -> no_store(zev_session:clear(zev_http:text(503,
            ~"Sign-out could not be confirmed. Close this browser on a shared device.")))
    end.

-doc """
Starts provider signup: `{ok, SessionData}` or `{error, rejected | unavailable}`.

Requires browser/integration middleware and configured same-origin callback.
Renew pending-flow data with `zev_session:renew/2`; present identical public
success/rejection messages and apply `account_response/1`. Local mode raises
`supabase_provider_accounts_required`.
""".
-spec sign_up(binary(), binary(), zev_http:context()) ->
    {ok, map()} | {error, rejected | unavailable}.
sign_up(Email, Password, Ctx) ->
    {Authority, Callback} = account_settings(Ctx),
    flow_result(zev_supabase_sessions:sign_up(Authority, Email, Password, Callback)).

-doc """
Starts provider recovery: `{ok, SessionData}` or `{error, rejected | unavailable}`.

Uses `sign_up/3`'s middleware, same-origin callback, renewal and account-response
requirements. Pending data grants no private-page access; email links must
return to the initiating browser.
""".
-spec recover(binary(), zev_http:context()) ->
    {ok, map()} | {error, rejected | unavailable}.
recover(Email, Ctx) ->
    {Authority, Callback} = account_settings(Ctx),
    flow_result(zev_supabase_sessions:recover(Authority, Email, Callback)).

flow_result({ok, Handle}) -> {ok, #{supabase_flow => Handle}};
flow_result(Error) -> Error.

-doc """
Exchanges `Code` with the flow handle read only from the browser session.

Returns `{ok, signup, SessionData}` (login) or `{ok, recovery, SessionData}`
(restricted; no private-page access). Renew data, apply `account_response/1`,
then immediately redirect to a fixed clean URL. Requires `sign_up/3`'s account
middleware/callback. Consumes the flow before provider exchange.
Missing/consumed/expired flow returns `{error, unauthorized}`; service/storage
failure returns `{error, unavailable}`.
""".
-spec confirm(binary(), zev_http:context()) ->
    {ok, signup | recovery, map()} | {error, unauthorized | unavailable}.
confirm(Code, Ctx) ->
    {Authority, _} = account_settings(Ctx),
    Flow = zev_session:get(supabase_flow, Ctx, undefined),
    case zev_supabase_sessions:confirm(Authority, Flow, Code) of
        {ok, signup, Handle, _UserId} -> {ok, signup, #{supabase_handle => Handle}};
        {ok, recovery, Handle} -> {ok, recovery, #{supabase_recovery => Handle}};
        Error -> Error
    end.

-doc """
Updates the password using only the session's restricted recovery handle.

Requires account middleware/configured provider accounts. Returns `ok` or
`{error, rejected | unauthorized | unavailable}`. Invalidates local logins before
provider update. After a definite rejection the original handle permits
up to three attempts total. The third rejection returns `unauthorized`.
Request a new link in that case. Other outcomes consume the handle. After success clear the session and require
fresh login. Apply `account_response/1` to success/errors.
""".
-spec reset_password(binary(), zev_http:context()) ->
    ok | {error, rejected | unauthorized | unavailable}.
reset_password(Password, Ctx) ->
    {Authority, _} = account_settings(Ctx),
    zev_supabase_sessions:reset_password(Authority,
        zev_session:get(supabase_recovery, Ctx, undefined), Password).

account_settings(Ctx) ->
    Origin = zev_session:origin(Ctx),
    case config(connection(Ctx)) of
        #{mode := supabase, authority := Authority, callback_url := Callback} ->
            case callback_origin(Callback) of
                Origin -> {Authority, Callback};
                _ -> error(supabase_callback_origin_mismatch, [])
            end;
        #{mode := local} -> error(supabase_provider_accounts_required, []);
        _ -> error(supabase_callback_url_required, [])
    end.

callback_origin(Callback) ->
    zev_options:require(is_binary(Callback) andalso byte_size(Callback) =< 2048,
        supabase_web, callback_url, expected_callback_url),
    zev_options:require(lists:all(fun(C) -> C > 32 andalso C < 127 end,
        binary_to_list(Callback)), supabase_web, callback_url, expected_callback_url),
    case uri_string:parse(Callback) of
        #{scheme := Scheme, host := _, path := <<"/", _/binary>>} = Parts ->
            zev_options:require(map_size(maps:without([scheme, host, port, path], Parts)) =:= 0,
                supabase_web, callback_url, expected_callback_url),
            Origin = uri_string:recompose(Parts#{path => <<>>}),
            zev_options:require(zev_origin:valid(Origin) andalso
                (Scheme =:= ~"https" orelse zev_origin:loopback(Origin)),
                supabase_web, callback_url, expected_callback_url),
            %% Compared with the session origin, which is stored in this form.
            zev_origin:canonical(Origin);
        _ -> zev_options:require(false, supabase_web, callback_url, expected_callback_url)
    end.

-doc """
Adds `cache-control: no-store` to account responses, including errors/callback
redirects, preserving the response/result shape.

Plain responses/redirects get `referrer-policy: no-referrer`; render results get
`same-origin` to retain origins for CSRF checks.
""".
-spec account_response(zev_session:result()) -> zev_session:result().
account_response(#{headers := Headers} = Response) ->
    no_store(Response#{headers => Headers#{~"referrer-policy" => ~"no-referrer"}});
account_response({render, Data}) -> account_response({render, Data, #{}});
account_response({render, Data, Options}) ->
    Headers = maps:get(headers, Options, #{}),
    no_store({render, Data, Options#{headers => Headers#{~"referrer-policy" => ~"same-origin"}}}).

session_key(#{mode := supabase}) -> supabase_handle;
session_key(#{mode := local}) -> local_user_id.
connection(#{zev_supabase := Connection}) -> Connection;
connection(_) -> error(supabase_middleware_required).
config({zev_supabase_web, Read}) when is_function(Read, 0) -> Read().

no_store(#{headers := Headers} = Response) ->
    Response#{headers => Headers#{~"cache-control" => ~"no-store"}};
no_store({render, Data}) -> no_store({render, Data, #{}});
no_store({render, Data, Options}) ->
    Headers = maps:get(headers, Options, #{}),
    {render, Data, Options#{headers => Headers#{~"cache-control" => ~"no-store"}}}.
