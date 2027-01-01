-module(zev_api).
-moduledoc """
Opt-in JSON responses and authentication for HTTP routes.
Use public, application-defined codes and field names only. Never pass
raw exceptions, validator input, credentials or provider replies as codes.
""".
-compile(warn_missing_doc).
-export([failure/2, invalid/1, framework_error/1, json_body/1, bearer/1,
    require_bearer/1, require_session/1, principal/1]).

-doc "Returns a JSON error with the supplied HTTP status and public code.".
-spec failure(400..599, atom()) -> zev_http:response().
failure(Status, Code) when Status >= 400, Status =< 599, is_atom(Code) ->
    zev_http:json(Status, #{error => Code}).

-doc "Returns 422 with a map of public field names to validation codes.".
-spec invalid(#{binary() => atom()}) -> zev_http:response().
invalid(Fields) when is_map(Fields) ->
    zev_http:json(422, #{error => invalid, fields => Fields}).

-doc "Use as the zev_web error_handler. Includes the diagnostic ID on exceptions.".
-spec framework_error(map()) -> zev_http:response().
framework_error(#{error := #{status := Status, reason := Reason} = Error}) ->
    zev_http:json(Status, (maps:with([error_id], Error))#{error => Reason}).

-doc "Decodes with zev_http defaults or returns a ready-to-send JSON response.".
-spec json_body(zev_http:context()) -> {ok, json:decode_value()} | {error, zev_http:response()}.
json_body(Ctx) ->
    case zev_http:json_body(Ctx) of
        {ok, _} = Result -> Result;
        {error, 400} -> {error, failure(400, bad_json)};
        {error, 413} -> {error, failure(413, payload_too_large)};
        {error, 415} -> {error, failure(415, unsupported_media_type)}
    end.

-doc "Parses one Authorization bearer token without verifying it. Ignores cookies and query strings.".
-spec bearer(zev_http:context()) -> {ok, binary()} | error.
bearer(#{request := #{headers := Headers}}) ->
    %% Header bytes need not be UTF-8.
    case re:run(maps:get(~"authorization", Headers, <<>>),
            ~B|^bearer ([A-Za-z0-9._~+/-]+=*)\z|, [caseless, {capture, [1], binary}]) of
        {match, [Token]} -> {ok, Token};
        _ -> error
    end.

-doc "Authentication callback result. Only an explicit success grants access.".
-type result() :: {ok, term()} | denied | error | {error, term()}.

-doc """
Verifies a bearer token, never falling back to the browser session.
Return {ok, Principal}, {error, unavailable} for 503 or denied for 401.
Use TLS. The verifier owns expiry and revocation checks.
""".
-spec require_bearer(fun((binary()) -> result())) -> zev_http:middleware().
require_bearer(Verify) when is_function(Verify, 1) ->
    fun(Ctx, Next) ->
        Result = case bearer(Ctx) of
            {ok, Token} -> verify(Verify, Token);
            error -> denied
        end,
        protect(bearer, Result, Ctx, Next)
    end.

-doc """
Resolve a session after browser middleware. The callback must read the
session and check its authority. Same result contract as require_bearer/1.
Keep CSRF protection on unsafe methods and validate socket origins separately.
""".
-spec require_session(fun((zev_http:context()) -> result())) -> zev_http:middleware().
require_session(Resolve) when is_function(Resolve, 1) ->
    fun(Ctx, Next) -> protect(session, verify(Resolve, Ctx), Ctx, Next) end.

verify(Fun, Value) ->
    try Fun(Value) catch _:_ -> {error, unavailable} end.

protect(Mode, Result, Ctx, Next) ->
    Response = case Result of
        {ok, Identity} -> Next(zev_http:assign(?MODULE, Identity, Ctx));
        {error, unavailable} -> failure(503, unavailable);
        _ when Mode =:= bearer ->
            zev_http:header(~"www-authenticate", ~"Bearer", failure(401, unauthorized));
        _ -> failure(401, unauthorized)
    end,
    no_store(Response).

no_store({render, Data}) -> no_store({render, Data, #{}});
no_store({render, Data, Options}) ->
    Headers = maps:get(headers, Options, #{}),
    {render, Data, Options#{headers => Headers#{~"cache-control" => ~"no-store"}}};
no_store(Response) -> zev_http:header(~"cache-control", ~"no-store", Response).

-doc "Returns the principal assigned by require_session/1 or require_bearer/1.".
-spec principal(zev_http:context()) -> term().
principal(#{state := #{?MODULE := Identity}}) -> Identity.
