-module(zev_csrf).
-moduledoc """
CSRF protection for cookie-authenticated browser routes; place after
`zev_session:middleware/1`. GET/HEAD assign `csrf`. A fresh session is
saved automatically only for a literal token in a GET body or GET/HEAD
response header. Use `zev_session:ensure/1` for transformed tokens or to
bind a stream to a new session before sending its first event. Every
stream behind this middleware requires a session, including streams with
the default authorizer. Serve public streams outside the browser pipeline.
OPTIONS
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
-spec middleware() -> zev_http:middleware().
middleware() -> middleware(#{}).
-doc """
Defaults: `origins => []`, `errors => text` (alternative `json`). Invalid/unknown
settings raise `{invalid_option, csrf, Key, Reason}`. The optional `form` map
uses `zev_http:form/2` options and validation errors. It applies even with
a header token. The reserved field `csrf` cannot be a list field.

Session origin is always allowed; extra origins must be exact pathless HTTP(S)
origins. A configured origin may write its scheme's default port
(`https://app.test:443`): it means the same origin without it, which is what
browsers send. Check Origin first, Referer only when absent. Missing/malformed evidence,
fresh sessions or missing/ambiguous/wrong tokens return 403. Form parsing retains
the parser status (e.g. 400/413) with `invalid_csrf_submission`. JSON errors expose
an `error` code; text uses generic rejection. Missing session middleware raises
`session_middleware_required`.
""".
-spec middleware(map()) -> zev_http:middleware().
middleware(Options) ->
    zev_options:allowed(Options, [origins, errors, form], csrf),
    Form = maps:get(form, Options, #{}),
    Parse = zev_http:form_parser(Form),
    zev_options:require(not lists:member(~"csrf", maps:get(list_fields, Form, [])),
        csrf, form, reserved_csrf_field),
    Origins = maps:get(origins, Options, []),
    zev_options:require(is_list(Origins) andalso lists:all(fun zev_origin:valid/1, Origins),
        csrf, origins, expected_origin_list),
    ExtraOrigins = lists:map(fun zev_origin:canonical/1, Origins),
    Format = maps:get(errors, Options, text),
    zev_options:require(lists:member(Format, [text, json]), csrf, errors, expected_text_or_json),
    fun(Ctx, Next) ->
        Token = zev_session:token(Ctx),
        #{request := #{method := Method, headers := Headers},
          zev_session := #{fresh := Fresh}} = Ctx,
        Origin = zev_session:origin(Ctx),
        case Method of
            <<"OPTIONS">> -> Next(Ctx);
            Safe when Safe =:= <<"GET">>; Safe =:= <<"HEAD">> ->
                Response = Next(zev_http:assign(csrf, Token, Ctx)),
                case not Fresh orelse rendered(Safe, Token, Response) of
                    true -> zev_session:ensure(Response);
                    false -> tokenless(Response, Ctx)
                end;
            _ ->
                %% No Authorization-header bypass. Bearer-only routes omit this
                %% middleware and must never fall back to cookie authentication.
                case not Fresh andalso zev_origin:matches(Headers, [Origin | ExtraOrigins]) of
                    false -> failure(403, csrf_rejected, Format);
                    true -> verify_submission(Ctx, Next, Token, Format, Parse)
                end
        end
    end.

%% The session middleware guards an existing or explicitly ensured stream.
%% Never turn a formerly session-bound stream into an unguarded one.
tokenless(#{stream := #{authorize := Existing} = Stream} = Response, Ctx) ->
    case lists:member(ensure, maps:get(zev_session, Response, [])) of
        true -> Response;
        false ->
            Guard = zev_session:guard(Ctx),
            Response#{stream := Stream#{authorize := fun() -> Guard() andalso Existing() end}}
    end;
tokenless(Response, _) -> Response.

rendered(Method, Token, Response) ->
    lists:any(fun(Value) -> binary:match(Value, Token) =/= nomatch end,
        maps:values(maps:get(headers, Response, #{}))) orelse
        (Method =:= ~"GET" andalso contains(erlang:iolist_to_iovec(maps:get(body, Response, <<>>)), <<>>, Token)).

%% A token may cross iodata boundaries. Keep only a token-sized overlap
%% rather than copying a whole page into a contiguous binary.
contains([], _, _) -> false;
contains([Part | Rest], Tail, Token) ->
    N = byte_size(Token) - 1,
    Prefix = binary:part(Part, 0, min(N, byte_size(Part))),
    Joint = <<Tail/binary, Prefix/binary>>,
    binary:match(Part, Token) =/= nomatch orelse binary:match(Joint, Token) =/= nomatch orelse
        begin
            Last = case byte_size(Part) >= N of true -> Part; false -> Joint end,
            Size = min(N, byte_size(Last)),
            contains(Rest, binary:part(Last, byte_size(Last), -Size), Token)
        end.

verify_submission(Ctx, Next, Token, Format, Parse) ->
    case submitted(Ctx, Parse) of
        {ok, Supplied, NextCtx} ->
            case equal(Token, Supplied) of
                true -> Next(zev_http:assign(csrf, Token, NextCtx));
                false -> failure(403, csrf_rejected, Format)
            end;
        {error, Status} -> failure(Status, invalid_csrf_submission, Format)
    end.

submitted(#{request := #{headers := Headers}} = Ctx, Parse) ->
    Header = maps:find(<<"x-csrf-token">>, Headers),
    ContentType = maps:get(<<"content-type">>, Headers, <<>>),
    [Media | _] = binary:split(ContentType, <<";">>, [global]),
    %% Header bytes need not be valid UTF-8, which `string` requires of a binary.
    %% Compare a byte list as `zev_http:form/1` does: only ASCII matches a form.
    case string:lowercase(string:trim(binary_to_list(Media), both, " \t")) of
        "application/x-www-form-urlencoded" ->
            case Parse(Ctx) of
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
