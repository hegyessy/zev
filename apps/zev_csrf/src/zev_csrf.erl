-module(zev_csrf).
-moduledoc """
CSRF protection for cookie-authenticated browser routes; place after
`zev_session:middleware/1`. GET/HEAD assign `csrf` and ensure the session; OPTIONS
passes through. These methods must not change business data. Other methods need
an existing session, approved origin and exactly one token.

Submit a 64-byte token via `x-csrf-token` or `application/x-www-form-urlencoded`
form field `csrf`, never both (even matching) or in URLs. Valid forms are assigned as `form`, token removed.
Length-checked tokens use `crypto:hash_equals/2`. No identity/permission checks.
Bearer-only routes should omit this middleware and never fall back to cookie auth.
""".
-compile(warn_missing_doc).
-export([middleware/0, middleware/1]).

-doc """
Default CSRF middleware: no extra origins, text errors. Equivalent to `middleware(#{})`.
""".
middleware() -> middleware(#{}).
-doc """
Defaults: `origins => []`, `errors => text` (alternative `json`). Invalid/unknown
settings raise `{invalid_option, csrf, Key, Reason}`.

Session origin is always allowed; extra origins must be exact pathless HTTP(S)
origins. Check Origin first, Referer only when absent. Missing/malformed evidence,
fresh sessions or missing/ambiguous/wrong tokens return 403. Form parsing retains
the parser status (e.g. 400/413) with `invalid_csrf_submission`. JSON errors expose
an `error` code; text uses generic rejection. Missing session middleware raises
`session_middleware_required`.
""".
middleware(Options) ->
    zev_options:allowed(Options, [origins, errors], csrf),
    ExtraOrigins = maps:get(origins, Options, []),
    zev_options:require(is_list(ExtraOrigins) andalso lists:all(fun zev_origin:valid/1, ExtraOrigins),
        csrf, origins, expected_origin_list),
    Format = maps:get(errors, Options, text),
    zev_options:require(lists:member(Format, [text, json]), csrf, errors, expected_text_or_json),
    fun(Ctx, Next) ->
        Token = zev_session:token(Ctx),
        #{request := #{method := Method, headers := Headers},
          zev_session := #{config := #{origin := Origin}, fresh := Fresh}} = Ctx,
        case Method of
            <<"OPTIONS">> -> Next(Ctx);
            Safe when Safe =:= <<"GET">>; Safe =:= <<"HEAD">> ->
                zev_session:ensure(Next(zev_http:assign(csrf, Token, Ctx)));
            _ ->
                %% No Authorization-header bypass. Bearer-only routes omit this
                %% middleware and must never fall back to cookie authentication.
                case not Fresh andalso zev_origin:matches(Headers, [Origin | ExtraOrigins]) of
                    false -> failure(403, csrf_rejected, Format);
                    true -> verify_submission(Ctx, Next, Token, Format)
                end
        end
    end.

verify_submission(Ctx, Next, Token, Format) ->
    case submitted(Ctx) of
        {ok, Supplied, NextCtx} ->
            case equal(Token, Supplied) of
                true -> Next(zev_http:assign(csrf, Token, NextCtx));
                false -> failure(403, csrf_rejected, Format)
            end;
        {error, Status} -> failure(Status, invalid_csrf_submission, Format)
    end.

submitted(#{request := #{headers := Headers}} = Ctx) ->
    Header = maps:find(<<"x-csrf-token">>, Headers),
    ContentType = maps:get(<<"content-type">>, Headers, <<>>),
    [Media | _] = binary:split(ContentType, <<";">>, [global]),
    %% Header bytes need not be valid UTF-8, which `string` requires of a binary.
    %% Compare a byte list as `zev_http:form/1` does: only ASCII matches a form.
    case string:lowercase(string:trim(binary_to_list(Media), both, " \t")) of
        "application/x-www-form-urlencoded" ->
            case zev_http:form(Ctx) of
                {ok, Fields} ->
                    FormToken = maps:find(<<"csrf">>, Fields),
                    NextCtx = zev_http:assign(form, maps:remove(<<"csrf">>, Fields), Ctx),
                    select(Header, FormToken, NextCtx);
                Error -> Error
            end;
        _ -> select(Header, error, Ctx)
    end.
select({ok, Token}, error, Ctx) -> {ok, Token, Ctx};
select(error, {ok, Token}, Ctx) -> {ok, Token, Ctx};
select(_, _, _) -> {error, 403}.
equal(Expected, Token) when is_binary(Token), byte_size(Token) =:= 64 ->
    crypto:hash_equals(Expected, Token);
equal(_, _) -> false.
failure(Status, Code, json) -> zev_http:json(Status, #{error => Code});
failure(Status, _, text) -> zev_http:text(Status, <<"Request rejected. Reload the page and try again.">>).
